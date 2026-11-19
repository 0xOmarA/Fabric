import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The Service "Open in Fabric" (the owner's request of 2026-11-17): a request's text, a URL first, then plain text,
/// goes to the role's task as a link a person asked to open (`AppEvent.openLink`), and a request with neither still goes,
/// as empty text the queue refuses on the window. The provider is registered only by a bundle that declares the
/// Service, so the test host and the test copies (which carry none) never answer a request meant for the owner's
/// Fabric. Every request is played on a pasteboard of its own, never the general one. Made-up IDs on example.org.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkServiceTests {
    /// A link to the message `$launch` of `!plans:example.org`.
    static let message = "https://matrix.to/#/!plans:example.org/$launch?via=example.org"

    /// A pasteboard of the test's own holding `text` as `type` (nothing for nil).
    static func pasteboard(_ text: String?, as type: NSPasteboard.PasteboardType = .string) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-link-service-\(UUID().uuidString)"))
        pasteboard.clearContents()
        if let text {
            pasteboard.declareTypes([type], owner: nil)
            pasteboard.setString(text, forType: type)
        }
        return pasteboard
    }

    /// The delegate's Service hands each request's text to the role's task in order: a URL, plain text, and empty text
    /// for a request with neither. Fails if a request is dropped, read from anywhere but its own pasteboard, or sent as
    /// anything but a link to open.
    @Test func eachRequestGoesToTheRoleAsALinkToOpen() async throws {
        // Arrange
        let scene = try AppScene()
        let events = AppEvents()
        let delegate = AppDelegate(composition: scene.composition(), events: events)
        let boards = [Self.pasteboard("matrix:u/alice:example.org", as: .URL), Self.pasteboard(Self.message), Self.pasteboard(nil)]
        defer { boards.forEach { $0.releaseGlobally() } }

        // Act
        for board in boards {
            delegate.linkService.request(board)
        }
        var received: [AppEvent] = []
        for await event in events.stream {
            received.append(event)
            if received.count == boards.count {
                break
            }
        }

        // Assert
        #expect(received == [.openLink("matrix:u/alice:example.org"), .openLink(Self.message), .openLink("")])
        #expect(LinkService.instancesRespond(to: NSSelectorFromString(LinkService.message + ":userData:error:")))
    }

    /// The provider answers only for a bundle whose `Info.plist` declares the Service's method: a bundle rendered with
    /// it does, the test host and a bundle without it (a test copy) do not. Fails if a bundle without the Service would
    /// register the provider, or the real app's would not.
    @Test func onlyABundleDeclaringTheServiceRegistersIt() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "link-service")
        let declaring = try Self.bundle(in: folder, named: "Declaring", services: [["NSMessage": LinkService.message, "NSPortName": "Fabric"]])
        let stripped = try Self.bundle(in: folder, named: "Stripped", services: nil)
        let other = try Self.bundle(in: folder, named: "Other", services: [["NSMessage": "somethingElse", "NSPortName": "Fabric"]])

        // Act
        let answers = [declaring, stripped, other, Bundle.main].map(LinkService.declares(in:))

        // Assert
        #expect(answers == [true, false, false, false])
    }

    /// A bundle in `folder` whose `Info.plist` holds `services` as its `NSServices` (none for nil).
    static func bundle(in folder: URL, named name: String, services: [[String: String]]?) throws -> Bundle {
        let app = folder.appending(path: "\(name).app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "org.example.\(name.lowercased())", "CFBundlePackageType": "APPL"]
        info["NSServices"] = services
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: app.appending(path: "Contents/Info.plist"))
        return try #require(Bundle(url: app))
    }
}
