import AppKit
import FabricComponents
import Testing

/// Members visibly hold a row while tracking a native press.
@MainActor
struct MemberPressTableGalleryTests {
    /// Pointer-down holds the row, a drag cancels it, and only an in-row release opens it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aMemberOpensOnlyOnTheHeldRowsRelease(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let colours = DetailsGalleryPictures.palette(appearance)
        let size = CGSize(width: 380, height: DetailsMemberRowMetrics.height)
        let table = MemberPressTable(frame: CGRect(origin: .zero, size: size))
        let tableHost = NSScrollView(frame: table.frame)
        tableHost.documentView = table
        let rowCount = SingleMemberRow()
        let column = NSTableColumn(identifier: .init("member"))
        column.width = size.width
        table.addTableColumn(column)
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = size.height
        table.dataSource = rowCount
        table.reloadData()
        tableHost.layoutSubtreeIfNeeded()
        let picture = try DetailsMemberRowGalleryTests.portrait()
        let face = DetailsMemberRowFace(
            inset: 28, portrait: picture, name: NSTextField(labelWithString: "Mara Avery"),
            detail: NSTextField(labelWithString: ""), more: DetailsGalleryPictures.button("⋯", ink: colours.ink))
        face.memberName.textColor = colours.ink
        let light = appearance == .light || appearance == .increasedLight
        let restingInk = colours.ink.withAlphaComponent(appearance.increasedContrast ? 0.06 : (light ? 0.03 : 0.035))
        let heldInk = colours.ink.withAlphaComponent(appearance.increasedContrast ? 0.16 : 0.10)
        let plate = HeldMemberPlate(hover: restingInk, pressed: heldInk)
        plate.addSubview(face)
        face.frame = CGRect(origin: .zero, size: size)
        var member = "mara"
        var held: Int?
        var opened: [Int] = []
        var drags: [CGPoint] = []
        table.memberAt = { $0 == 0 ? AnyHashable(member) : nil }
        table.heldRowChanged = { row in
            held = row
            plate.isHeld = row != nil
        }
        table.pointerDragged = { drags.append($0) }
        table.openMember = { opened.append($0) }
        let first = table.rect(ofRow: 0)
        let centre = CGPoint(x: first.midX, y: first.midY)
        try #require(table.visibleRect.contains(centre) && table.row(at: centre) == 0, "row \(first) in \(table.visibleRect)")
        let inside = table.convert(centre, to: nil)
        let outside = table.convert(CGPoint(x: table.visibleRect.maxX + 1, y: first.midY), to: nil)
        let down = try Self.event(.leftMouseDown, at: inside)
        let drag = try Self.event(.leftMouseDragged, at: outside)
        let up = try Self.event(.leftMouseUp, at: inside)

        // Act
        let hover = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(plate, size: size, appearance: appearance)
        })
        table.mouseDown(with: down)
        let onDown = held
        let actionsOnDown = opened
        let selectionOnDown = table.selectedRow
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(plate, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(hover, named: "details-member-hover", appearance: appearance)
        try DetailsGalleryPictures.write(bitmap, named: "details-member-pressed", appearance: appearance)
        table.mouseDragged(with: drag)
        let onDrag = held
        table.mouseUp(with: up)
        let actionsAfterDrag = opened
        table.mouseDown(with: down)
        member = "celia"
        table.checkHeldMember()
        table.mouseUp(with: up)
        let actionsAfterReuse = opened
        table.mouseDown(with: down)
        table.mouseUp(with: up)

        // Assert
        #expect(onDown == 0 && actionsOnDown.isEmpty && selectionOnDown == -1)
        #expect(onDrag == nil && drags == [outside] && actionsAfterDrag.isEmpty && actionsAfterReuse.isEmpty)
        #expect(opened == [0] && held == nil && table.selectedRow == 0)
        #expect(hover.representation(using: .png, properties: [:]) != bitmap.representation(using: .png, properties: [:]))
        withExtendedLifetime((tableHost, rowCount)) {}
    }

    /// Makes an AppKit event in the offscreen table's base coordinates.
    private static func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }
}

/// Keeps one native row fitted during the offscreen event sequence.
@MainActor
private final class SingleMemberRow: NSObject, NSTableViewDataSource {
    /// Supplies the only member to the gallery.
    func numberOfRows(in tableView: NSTableView) -> Int { 1 }
}

/// Hosts the actual member plate below the fitted identity.
private final class HeldMemberPlate: NSView {
    /// The hover ink restored when a press leaves the row.
    private let hover: NSColor
    /// The ink applied between down and release.
    private let pressed: NSColor
    /// The state received from native table tracking.
    var isHeld = false {
        didSet { needsDisplay = true }
    }

    /// Captures the role inks resolved for the requested appearance.
    init(hover: NSColor, pressed: NSColor) {
        self.hover = hover
        self.pressed = pressed
        super.init(frame: .zero)
    }

    /// The gallery binds its explicit palette in code.
    required init?(coder: NSCoder) { nil }

    /// Uses the production rounded path in both states.
    override func draw(_ dirtyRect: NSRect) {
        let plate = SidebarRowPlate(
            .compactConversation, in: bounds.insetBy(dx: 0, dy: 2),
            metrics: .init(compactInset: 12, compactRadius: 8, focusMargin: 0, focusWidth: 0))
        plate.drawFill(isHeld ? pressed : hover)
    }
}
