import AppKit
import FabricComponents
import Testing

/// The conditions that stop Decline All use the existing native prompt layout.
@MainActor
struct InvitationPreflightGalleryTests {
    /// The copy and available action in the window's batch feedback.
    enum Scenario: CaseIterable, Sendable {
        /// The user invoked the menu after fewer than two invitations remained.
        case changedList
        /// The current invitations cannot be read.
        case unreadable
        /// One confirmed batch member still needs a decline.
        case oneRefused
        /// Several batch members still need a decline.
        case severalRefused

        /// The prompt's short explanation.
        var sentence: String {
            switch self {
            case .changedList: "Your invitations changed. Fewer than two remain."
            case .unreadable: "Fabric couldn’t read your invitations."
            case .oneRefused: "Fabric couldn’t decline one invitation."
            case .severalRefused: "Fabric couldn’t decline 2 invitations."
            }
        }
    }

    /// A failed read or decline offers Retry. A reduced count simply explains the unavailable action.
    @Test(arguments: ComponentGalleryAppearance.allCases, Scenario.allCases)
    func thePromptFitsTheBatchResult(_ appearance: ComponentGalleryAppearance, _ scenario: Scenario) throws {
        // Arrange
        let canRetry = scenario != .changedList
        let surface = AppKitFormLayout.sheetContainer(cancel: {})
        let native = try #require(NSAppearance(named: appearance.appearance))
        surface.wantsLayer = true
        native.performAsCurrentDrawingAppearance { surface.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
        let words = NSTextField(wrappingLabelWithString: scenario.sentence)
        words.font = .systemFont(ofSize: 22, weight: .bold)
        words.preferredMaxLayoutWidth = 400
        let close = NSButton(title: "×", target: nil, action: nil)
        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        let forward = NSButton(title: canRetry ? "Try Again" : "OK", target: nil, action: nil)
        let actions = canRetry ? [cancel, forward] : [forward]

        // Act
        AppKitFormLayout.installSheet(in: surface, width: 480, inset: 24, title: words, subtitle: nil, close: close,
                                      body: AppKitFormLayout.column([], spacing: 0), titleGap: 24, notice: nil, leading: nil, actions: actions)
        let size = surface.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in surface })
        try FrameGalleryPicture.write(bitmap, named: "invitation-batch-\(scenario)-\(appearance)")
        let wordsFrame = words.convert(words.bounds, to: surface)
        let actionFrame = forward.convert(forward.bounds, to: surface)
        let closeFrame = close.convert(close.bounds, to: surface)
        let wordsMeasure = try #require(words.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: wordsFrame.width, height: 1000)))
        let heading = words.alignmentRect(forFrame: wordsFrame)

        // Assert
        #expect(size.width == 480 && heading.minX == 24 && heading.maxX < closeFrame.minX, "\(size), heading \(heading), close \(closeFrame)")
        #expect(wordsFrame.height >= wordsMeasure.height && actionFrame.minY > wordsFrame.maxY)
        #expect(surface.bounds.contains(actionFrame) && surface.bounds.contains(closeFrame))
        #expect(cancel.isDescendant(of: surface) == canRetry)
    }
}
