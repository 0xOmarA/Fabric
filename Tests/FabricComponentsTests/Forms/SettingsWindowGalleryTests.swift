import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The shared Settings chrome under resizing and in every appearance.
@MainActor
struct SettingsWindowGalleryTests {
    /// Native layout keeps a full-width title above navigation and content at every supported height.
    @Test(arguments: [480.0, 640.0, 920.0])
    func titleStaysPinnedAndNavigationKeepsItsWidth(height: Double) {
        // Arrange
        let root = NSView(frame: SettingsWindowLayout.initialFrame)
        let title = NSView()
        let columns = NSView()
        let navigation = NSView()
        let content = NSView()

        // Act
        SettingsWindowLayout.installColumns(navigation: navigation, width: 221, content: content, in: columns)
        SettingsWindowLayout.installTitle(title, above: columns, in: root)
        root.setFrameSize(CGSize(width: 780, height: height))
        root.layoutSubtreeIfNeeded()

        // Assert
        #expect(title.frame == CGRect(x: 0, y: height - 77, width: 780, height: 77))
        #expect(columns.frame == CGRect(x: 0, y: 0, width: 780, height: height - 77))
        #expect(navigation.frame == CGRect(x: 0, y: 0, width: 221, height: height - 77))
        #expect(content.frame == CGRect(x: 221, y: 0, width: 559, height: height - 77))
    }

    /// A fitted sheet and the persistent window use their own insets and the same visible close size.
    @Test(arguments: ComponentGalleryAppearance.allCases, [420.0, 520.0])
    func titleBarKeepsBothTitleAndCloseAtTheirMeasuredEdges(appearance: ComponentGalleryAppearance, sheetWidth: Double) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let heading = NSView()
        let close = NSView()
        let sheetHeading = NSView()
        let sheetClose = NSView()

        // Act
        let settings = Self.host(FormTitleBar(style: .settings) {
            Slot(view: heading).frame(width: 140, height: 28)
        } close: {
            Slot(view: close).frame(width: 28, height: 28)
        }, width: 780, appearance: native)
        let sheet = Self.host(FormTitleBar(style: .sheet) {
            Slot(view: sheetHeading).frame(width: 140, height: 22)
        } close: {
            Slot(view: sheetClose).frame(width: 28, height: 28)
        }.padding(24), width: sheetWidth, appearance: native)

        // Assert
        #expect(Self.frame(heading, in: settings) == CGRect(x: 28, y: 24, width: 140, height: 28))
        #expect(Self.frame(close, in: settings) == CGRect(x: 728, y: 24, width: 28, height: 28))
        #expect(Self.frame(sheetHeading, in: sheet) == CGRect(x: 24, y: 27, width: 140, height: 22))
        #expect(Self.frame(sheetClose, in: sheet) == CGRect(x: sheetWidth - 50, y: 24, width: 28, height: 28))
    }

    /// Header and notice are optional and the first row keeps its own top and leading insets.
    @Test(arguments: ComponentGalleryAppearance.allCases, PaneState.allCases)
    func pinnedHeaderAndNoticeNeverChangeTheFormMeasure(appearance: ComponentGalleryAppearance, state: PaneState) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let header = NSView()
        let notice = NSView()
        let row = NSView()
        let account = state == .account || state == .accountWaiting
        let waiting = state == .waiting || state == .accountWaiting

        // Act
        let host = Self.host(SettingsPaneLayout(
            identity: 0, header: account ? Slot(view: header).frame(width: 559, height: 74) : nil,
            notice: waiting ? Slot(view: notice).frame(width: 400, height: 28) : nil, surface: .clear, separator: .black
        ) {
            Slot(view: row).frame(width: 496, height: 40)
        }.frame(height: 320), width: 559, appearance: native)

        // Assert
        let headerDepth: CGFloat = account ? 75 : 0
        let rowTop = headerDepth + (waiting ? 52 : 0) + 24
        #expect(Self.frame(header, in: host) == (account ? CGRect(x: 0, y: 0, width: 559, height: 74) : nil))
        let rowFrame = try #require(Self.frame(row, in: host))
        #expect(abs(rowFrame.minX - 28.5) <= 0.5)
        #expect(rowFrame == CGRect(x: rowFrame.minX, y: rowTop, width: 496, height: 40))
        #expect(Self.frame(notice, in: host) == (waiting ? CGRect(x: rowFrame.minX, y: headerDepth + 24, width: 400, height: 28) : nil))
    }

    /// A long duplicate account name cannot use the ID's reserved width in the 40 pt header.
    @Test(arguments: ComponentGalleryAppearance.allCases, ["alpha.example.org", "beta.example.org"])
    func duplicateLongNamesKeepTheirDistinctServer(appearance: ComponentGalleryAppearance, server: String) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let name = String(repeating: "Shared Account ", count: 8)
        let id = "@" + String(repeating: "local", count: 15) + ":" + server
        let label = SettingsAccountIdentifier(id, server: server, font: .systemFont(ofSize: 15))
        let slot = NSView()

        // Act
        let root = Self.host(SettingsAccountIdentity(identifier: label) {
            Text(name).font(.system(size: 18, weight: .bold))
        } detail: { _ in
            Slot(view: slot).frame(maxWidth: .infinity).frame(height: 17)
        }.frame(height: 40, alignment: .bottom), width: 498.5, appearance: native)
        let frame = try #require(Self.frame(slot, in: root))

        // Assert
        #expect(root.bounds.height == 40)
        #expect(label.complete == id)
        #expect(label.displayed.hasPrefix("@local"))
        #expect(label.displayed.hasSuffix("…:" + server))
        #expect(frame.width == label.width && frame.width > 100)
        #expect(frame.minX > 100 && frame.maxX < 498.5)
    }

    /// The header is specific to the account pane. An authorization notice can appear in either pane.
    enum PaneState: CaseIterable {
        /// An ordinary Settings pane.
        case ordinary
        /// Settings with a pending authorization notice.
        case waiting
        /// The account pane, with its account header and tabs.
        case account
        /// The account pane with a pending authorization notice.
        case accountWaiting
    }

    /// Realizes the view offscreen at the proposed dimensions.
    private static func host(_ view: some View, width: CGFloat, appearance: NSAppearance) -> NSView {
        let proposed = view.frame(width: width)
        let root = NSHostingView(rootView: proposed)
        root.appearance = appearance
        root.frame = CGRect(x: 0, y: 0, width: width, height: root.fittingSize.height)
        root.layoutSubtreeIfNeeded()
        return root
    }

    /// Reads a visible probe's frame in top-leading coordinates.
    private static func frame(_ view: NSView, in root: NSView) -> CGRect? {
        guard view.isDescendant(of: root) else {
            return nil
        }
        let measured = view.convert(view.bounds, to: root)
        return root.isFlipped ? measured : CGRect(
            x: measured.minX, y: root.bounds.height - measured.maxY, width: measured.width, height: measured.height
        )
    }

    /// A supplied native view lets the gallery read the frame assigned by the shared layout.
    private struct Slot: NSViewRepresentable {
        /// The slot's mounted view.
        let view: NSView

        /// Provides the same view the gallery inspects after layout.
        func makeNSView(context: Context) -> NSView { view }

        /// The probe has no display state of its own.
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
