import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Report conversation… in the details sheet's About tab (DESIGN.md 3.13.10, the real-app check B12): a full account on
/// a server advertising v1.13, which defined reporting a room, is offered it, as a button the window's accessibility
/// tree holds (what VoiceOver and the outside driver read), below the fold of the sheet too; one on a server that does
/// not advertise it is not.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReportConversationCompositionTests {
    /// The versions tuwunel advertises, as the real-app checks' server answers `GET /_matrix/client/versions`.
    nonisolated static let tuwunel = (1...19).map { "v1.\($0)" }

    /// The About tab's action rows of Room 0's details once they are drawn, by their titles as VoiceOver reads them.
    static func aboutButtons(of open: OpenWindow) async throws -> [String] {
        try await open.showRoomWithRows(open.rooms[0])
        open.window.openConversationDetails(tab: .about)
        await open.commandsSettled()
        let sheet = try #require(open.window.details.sheet)
        open.window.details.sheetWindow?.layoutIfNeeded()
        let window = try #require(open.window.details.sheetWindow)
        let drawn = sheet.aboutCards.flatMap(\.rowViews).filter { $0.accessibilityRole() == .button }.compactMap { $0.accessibilityLabel() }
        let read = Self.buttons(under: window)
        #expect(drawn.filter { $0 == L10n.detailsReportConversation() } == read.filter { $0 == L10n.detailsReportConversation() }, "drawn \(drawn), read \(read)")
        return read
    }

    /// The buttons VoiceOver and the outside driver read under `element`, by label, walking accessibility children.
    static func buttons(under element: Any, depth: Int = 0) -> [String] {
        guard depth < 60, let node = element as? any NSAccessibilityProtocol else {
            return []
        }
        let own = node.accessibilityRole() == .button ? [node.accessibilityLabel() ?? node.accessibilityTitle() ?? ""] : []
        return own + (node.accessibilityChildren() ?? []).flatMap { buttons(under: $0, depth: depth + 1) }
    }

    /// The server facts the store holds for `versions`.
    static func facts(_ versions: [String]) throws -> ServerFacts {
        ServerFacts(
            versions: .known(SupportedVersions(versions: versions)), capabilities: .unknown(.notYetLoaded), mediaConfig: .unknown(.notYetLoaded),
            authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(1))
    }

    /// The server's versions known before launch, with and without v1.13: the row is there exactly with it.
    @Test(arguments: [(tuwunel, true), (["v1.1", "v1.12"], false)])
    func reportConversationFollowsTheServersVersions(_ versions: [String], _ offered: Bool) async throws {
        // Arrange
        let facts = try Self.facts(versions)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }

        // Act
        let buttons = try await Self.aboutButtons(of: open)
        await open.close()

        // Assert
        #expect(buttons.contains(L10n.detailsReportConversation()) == offered, "\(buttons)")
    }

    /// A first launch whose server answers its versions only after the window opened, as a sign-in's first refresh does:
    /// once they are read, the details offer Report conversation….
    @Test func reportConversationShowsOnceTheFirstRefreshReadTheVersions() async throws {
        // Arrange
        let quoted = Self.tuwunel.map { version in "\"" + version + "\"" }
        let body = "{\"versions\":[" + quoted.joined(separator: ",") + "]}"
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: body)
        }
        await open.scene.settle {
            guard case .known = open.session.capabilities.current.versions else {
                return false
            }
            return true
        }

        // Act
        let buttons = try await Self.aboutButtons(of: open)
        await open.close()

        // Assert
        #expect(buttons.contains(L10n.detailsReportConversation()), "\(buttons)")
    }
}
