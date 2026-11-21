import AppKit
import FabricComponents
import FabricCore
@testable import FabricUI
import Testing

/// Both member row variants embedded with their shipped typography and keyboard behavior.
@MainActor
struct MemberRowGalleryTests {
    /// Distinct ways the Details row's selection and hover interact.
    nonisolated enum DetailsState: CaseIterable, Sendable {
        /// Ordinary member with no active row action.
        case rest
        /// Pointer enters and reveals the contextual action.
        case hovered
        /// The chosen row in the keyboard-focused table.
        case keyboard
        /// A chosen row after the table loses keyboard focus.
        case inactiveSelection
        /// Pointer over the chosen row.
        case hoverAndKeyboard

        /// The pointer may reveal the action even without selection.
        var hovered: Bool { self == .hovered || self == .hoverAndKeyboard }
        /// Keyboard focus belongs to the table and the current selection together.
        var focused: Bool { self == .keyboard || self == .hoverAndKeyboard }
        /// The selected index can persist after focus leaves the table.
        var selected: Bool { focused || self == .inactiveSelection }
        /// The plate and menu button follow the same precedence.
        var showsAction: Bool { hovered || focused }
    }

    /// A missing plate, incorrect inset, inactive selection fill or a hidden menu action fails.
    @Test(arguments: DetailsState.allCases, DesignAppearance.allCases)
    func detailsKeepsItsPlateAndActionTogether(_ state: DetailsState, _ appearance: DesignAppearance) throws {
        // Arrange
        let size = CGSize(width: 560, height: 220)
        let background = FabricColor.resolved(.cardBackground, in: appearance)
        let host = SurfaceHost(colour: background, size: size)
        host.appearance = NSAppearance(named: appearance.name)
        let view = DetailsMembersView { _ in }
        let member = DetailsMember(id: try UserId("@tern:example.org"), name: "Tern", avatar: .personNotKnown, role: "Keeper")
        view.show(DetailsMembersContent(addPeople: false, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: [member])]))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        view.frame = host.bounds
        host.addSubview(view)
        host.layoutSubtreeIfNeeded()
        view.table.layoutSubtreeIfNeeded()
        let index = try #require(view.rows.firstIndex { if case .member = $0 { true } else { false } })
        let row = try #require(view.table.rowView(atRow: index, makeIfNecessary: true) as? MemberRowView)
        let cell = try #require(view.table.view(atColumn: 0, row: index, makeIfNecessary: true) as? DetailsMemberCell)

        // Act
        row.contrast = ContrastSetting(appearance)
        view.showHover(atRow: state.hovered ? index : nil)
        if state.selected {
            view.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        row.isEmphasized = state.focused
        row.layoutSubtreeIfNeeded()
        let frame = host.convert(view.table.rect(ofRow: index), from: view.table)
        let bitmap = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let probeY = host.bounds.height - frame.maxY + 8
        let gutter = bitmap.colour(atPoint: CGPoint(x: frame.minX + 5, y: probeY))
        let centre = bitmap.colour(atPoint: CGPoint(x: frame.midX, y: probeY))
        let plate = FabricColor.resolved(.rowHover, in: appearance).over(background)

        // Assert
        #expect(frame.height == 60)
        #expect(gutter.deltaE(to: background) < 1)
        #expect(centre.deltaE(to: state.showsAction ? plate : background) < 1)
        #expect(cell.more.isHidden == !state.showsAction)
        #expect(cell.pressTarget.accessibilityRole() == .cell)
    }

    /// A stale name, moved caption, unexpected action, or empty rendered row fails after reuse.
    @Test(arguments: [180.0, 320.0], DesignAppearance.allCases)
    func summaryReusesItsReadOnlyLabels(_ width: Double, _ appearance: DesignAppearance) throws {
        // Arrange
        let size = CGSize(width: width, height: MemberRowLayout.summaryHeight)
        let background = FabricColor.resolved(.cardBackground, in: appearance)
        let host = SurfaceHost(colour: background, size: size)
        host.appearance = NSAppearance(named: appearance.name)
        let row = MemberRowView(.summary)
        row.frame = host.bounds
        host.addSubview(row)
        row.show(.init(id: try UserId("@gull:example.org"), name: "Gull", detail: ""))

        // Act
        row.prepareForReuse()
        row.show(.init(id: try UserId("@tern:example.org"), name: "Tern", detail: "Invited"))
        host.layoutSubtreeIfNeeded()
        let labels = row.summaryLines
        let bitmap = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let name = try #require(labels.first)
        let detail = try #require(labels.last)
        let firstInk = Self.hasInk(in: name.frame, bitmap: bitmap, background: background)
        let detailInk = Self.hasInk(in: detail.frame, bitmap: bitmap, background: background)

        // Assert
        #expect(row.bounds.height == 32)
        #expect(labels.map(\.text) == ["Tern", "Invited"])
        #expect(name.frame == CGRect(x: 12, y: 7, width: width - 100, height: 18))
        #expect(detail.frame == CGRect(x: width - 84, y: 7, width: 72, height: 18))
        #expect(firstInk && detailInk)
        #expect(row.summaryTarget?.accessibilityRole() == .staticText)
        #expect(row.summaryTarget?.accessibilityLabel() == "Tern, Invited")
        #expect(row.summaryTarget?.accessibilityPerformPress() == false)
    }

    /// Finds glyph ink within a measured text box in a two-times bitmap.
    private static func hasInk(in rect: CGRect, bitmap: PixelGrid, background: SRGBValue) -> Bool {
        let columns = Int(rect.minX * 2)..<Int(rect.maxX * 2)
        let rows = Int(rect.minY * 2)..<Int(rect.maxY * 2)
        return rows.contains { y in columns.contains { x in bitmap[x: x, y: y].deltaE(to: background) > 10 } }
    }
}
