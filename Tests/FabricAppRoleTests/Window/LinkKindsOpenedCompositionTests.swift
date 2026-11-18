import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A message's `ftp:` or `magnet:` link (L3): a click, Open Link and VoiceOver's press each open nothing outside Fabric
/// and say why, where before one click handed it to another app; a web link still opens.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkKindsOpenedCompositionTests {
    /// A message holding a magnet link: such a link reaches the window only from a message's HTML (plain text links web
    /// and mail addresses only), its text the address itself, so no mismatched-address question comes first.
    static let magnet = Self.anchor("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")
    /// A message holding an ftp link, as the magnet one.
    static let ftp = Self.anchor("ftp://files.example.org/report.pdf")

    /// A formatted message whose one link goes to `address` and reads as `address`.
    static func anchor(_ address: String) -> String {
        #"{"msgtype":"m.text","body":"\#(address)","format":"org.matrix.custom.html","formatted_body":"<a href='\#(address)'>\#(address)</a>"}"#
    }

    /// Each press on a magnet or ftp link opens nothing and says Fabric opens web and email links only.
    @Test(arguments: MismatchedLinkCompositionTests.Press.allCases)
    func aPressOnAnFtpOrMagnetLinkOpensNothingAndSaysWhy(_ press: MismatchedLinkCompositionTests.Press) async throws {
        for content in [Self.magnet, Self.ftp] {
            // Arrange
            let shown = try await MismatchedLinkCompositionTests.show(content)
            let openedBefore = shown.open.window.statistics.externalLinksOpened

            // Act
            try MismatchedLinkCompositionTests.press(press, on: shown)
            await shown.open.commandsSettled()
            let said = shown.open.scene.prompts.informations
            let opened = shown.open.window.statistics.externalLinksOpened - openedBefore
            await shown.open.close()

            // Assert
            #expect(opened == 0)
            #expect(said == ["Fabric opens web and email links only. Copy this link's address to open it in another app."])
        }
    }
}
