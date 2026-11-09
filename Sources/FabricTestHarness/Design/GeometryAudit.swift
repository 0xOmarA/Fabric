/// DESIGN.md 5.5's geometry check over one render's sidecar: the frames of the window's fixed parts against the values
/// FabricUI's `FabricMetric` holds (handed in as a `GeometrySpec`, so the audit never holds a second copy of a token),
/// within 0.5 pt unless the spec gives another tolerance.
///
/// Each part is found by its class or its design region, and a part the window does not have is not judged (the
/// package that draws it checks it is there): the 40 pt band; the 28 pt toolbar items; the band's search field 28 pt
/// high, within `searchFieldWidth`'s bounds and starting at the list pane's trailing edge as Slack's does; the traffic
/// lights centred 20 pt from the top at x 19, 42 and 65; the 72 pt rail and the
/// list pane's 0 pt join with it; list rows on the list size's pitch; the 4 pt container inset above the narrow width
/// and none below it; the 87 pt headers; the 36 pt message avatar at 20 pt from the card's edge and the text column at
/// 68 pt; and the named parts of `GeometryAudit+Parts` (the rail's tiles, the list's header and selection, the cards'
/// corners and hairlines, the transcript's bars and bands, the composer and the side cards).
package enum GeometryAudit {
    /// The classes of the three traffic lights, close to zoom.
    package static let trafficLightClasses = ["_NSThemeCloseWidget", "_NSThemeWidget", "_NSThemeZoomWidget"]
    /// The class of the titlebar's container, whose height is the band.
    package static let bandClass = "NSTitlebarContainerView"
    /// The class of a toolbar item's view.
    package static let toolbarItemClass = "NSToolbarItemViewer"

    /// The findings of `sidecar` against `spec`, in the order of 5.5's list.
    package static func findings(in sidecar: RenderSidecar, spec: GeometrySpec) -> [DesignFinding] {
        let shown = sidecar.views.filter { $0.visibility == .shown && !$0.frame.isEmpty }
        let byID = Dictionary(sidecar.views.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var checks: [GeometryCheck] = []
        if let band = shown.first(where: { $0.className == bandClass }) {
            checks.append(GeometryCheck(element: "band height", measured: band.frame.height, expected: spec.band))
        }
        for item in shown where item.className == toolbarItemClass {
            // An item with a view of its own (the band, the in-call item) is as tall as the band; its view is the item.
            let view = shown.first { $0.parent == item.id && !$0.className.hasPrefix("NSToolbar") }
            checks.append(GeometryCheck(element: "toolbar item height", measured: (view ?? item).frame.height, expected: spec.toolbarItem))
        }
        if let search = shown.first(where: { $0.className.hasSuffix("SearchField") && inToolbar($0, byID) }) {
            checks.append(GeometryCheck(element: "search field height", measured: search.frame.height, expected: spec.toolbarItem))
            checks.append(GeometryCheck(element: "search field width", measured: search.frame.width, range: spec.searchFieldWidths))
            if let list = shown.first(where: { $0.region == .listPane }), list.frame.width >= spec.searchFollowsListFrom {
                checks.append(GeometryCheck(element: "search field leading", measured: search.frame.x, expected: list.frame.maxX))
            }
        }
        for (index, name) in trafficLightClasses.enumerated() {
            guard let light = shown.first(where: { $0.className == name }), spec.trafficLightCentres.indices.contains(index) else {
                continue
            }
            checks.append(GeometryCheck(element: "\(name) centre x", measured: light.frame.x + light.frame.width / 2, expected: spec.trafficLightCentres[index]))
            checks.append(GeometryCheck(element: "\(name) centre y", measured: light.frame.y + light.frame.height / 2, expected: spec.trafficLightTop))
        }
        let rail = shown.first { $0.region == .rail }
        if let rail {
            checks.append(GeometryCheck(element: "rail width", measured: rail.frame.width, expected: spec.railWidth))
        }
        let list = shown.first { $0.region == .listPane }
        if let rail, let list {
            checks.append(GeometryCheck(element: "list pane join with the rail", measured: list.frame.x - rail.frame.maxX, expected: 0))
        }
        if let list {
            for row in shown where row.row != .notARow && byID.ancestors(of: row).contains(where: { $0.id == list.id }) {
                checks.append(GeometryCheck(element: "list row pitch", measured: row.frame.height, expected: spec.listRowPitch))
            }
        }
        checks += gutterChecks(shown, sidecar: sidecar, spec: spec)
        for header in shown where header.region == .conversationHeader {
            checks.append(GeometryCheck(element: "header height", measured: header.frame.height, expected: spec.headerHeight))
        }
        checks += messageChecks(shown, byID: byID, spec: spec)
        checks += partChecks(shown, byID: byID, sidecar: sidecar, spec: spec)
        return checks.compactMap { check in
            let expected = check.expectation.nearest(to: check.measured)
            return abs(check.measured - expected) <= spec.tolerance + 1e-9
                ? nil
                : DesignFinding(
                    audit: .geometry, render: sidecar.render, view: nil,
                    problem: .geometry(element: check.element, measured: check.measured, expected: expected))
        }
    }

    /// The container's inset (2.9.12): above the narrow width each card stands `cardGutter` from the window's right and
    /// bottom edges when it reaches them; below it, none.
    private static func gutterChecks(_ shown: [SidecarView], sidecar: RenderSidecar, spec: GeometrySpec) -> [GeometryCheck] {
        let width = Double(sidecar.render.size.width)
        let height = Double(sidecar.render.size.height)
        let gutter = width >= spec.narrowWidth ? spec.cardGutter : 0
        var checks: [GeometryCheck] = []
        let cards = shown.filter { $0.region == .card }
        if let rightmost = cards.max(by: { $0.frame.maxX < $1.frame.maxX }) {
            checks.append(GeometryCheck(element: "right gutter", measured: width - rightmost.frame.maxX, expected: gutter))
        }
        for card in cards {
            checks.append(GeometryCheck(element: "bottom gutter", measured: height - card.frame.maxY, expected: gutter))
        }
        return checks
    }

    /// The message rows of the cards: the avatar's side and its inset from the card, and the text column's inset.
    private static func messageChecks(_ shown: [SidecarView], byID: [Int: SidecarView], spec: GeometrySpec) -> [GeometryCheck] {
        var checks: [GeometryCheck] = []
        for row in shown where row.region == .tableRow {
            let lineage = byID.ancestors(of: row)
            guard let card = lineage.first(where: { $0.region == .card }), lineage.contains(where: { $0.region == .cardDocument }) else {
                continue
            }
            let inside = shown.filter { byID.ancestors(of: $0).contains { $0.id == row.id } }
            if let avatar = inside.first(where: { $0.className.contains("Avatar") }) {
                checks.append(GeometryCheck(element: "message avatar side", measured: avatar.frame.width, expected: spec.messageAvatar))
                checks.append(GeometryCheck(element: "message avatar inset", measured: avatar.frame.x - card.frame.x, expected: spec.messageMargin))
                if let text = inside.filter({ !$0.textRuns.isEmpty && $0.frame.x > avatar.frame.maxX }).min(by: { $0.frame.x < $1.frame.x }) {
                    checks.append(GeometryCheck(element: "message text column", measured: text.frame.x - card.frame.x, expected: spec.textColumn))
                }
            }
        }
        return checks
    }

    /// Whether `view` sits in the toolbar band.
    private static func inToolbar(_ view: SidecarView, _ byID: [Int: SidecarView]) -> Bool {
        view.region == .toolbar || byID.ancestors(of: view).contains { $0.region == .toolbar }
    }
}

/// One measured value and what it must be.
struct GeometryCheck {
    /// What was measured.
    let element: String
    /// The measured value in points.
    let measured: Double
    /// What it must be.
    let expectation: GeometryExpectation

    /// A value that must be `expected`.
    init(element: String, measured: Double, expected: Double) {
        self.element = element
        self.measured = measured
        expectation = .exactly(expected)
    }

    /// A value that must lie in `range` (a resizable part's widths).
    init(element: String, measured: Double, range: ClosedRange<Double>) {
        self.element = element
        self.measured = measured
        expectation = .within(range)
    }

    /// A value that must be one of `values` (the composer's one and two rows).
    init(element: String, measured: Double, oneOf values: [Double]) {
        self.element = element
        self.measured = measured
        expectation = .oneOf(values)
    }
}

/// What a measured value must be.
enum GeometryExpectation {
    /// Exactly this value.
    case exactly(Double)
    /// A value in this range.
    case within(ClosedRange<Double>)
    /// One of these values.
    case oneOf([Double])

    /// The allowed value nearest to `measured`, which a finding reports as expected (`measured` itself when allowed).
    func nearest(to measured: Double) -> Double {
        switch self {
        case .exactly(let value): value
        case .within(let range): min(max(measured, range.lowerBound), range.upperBound)
        case .oneOf(let values): values.min { abs($0 - measured) < abs($1 - measured) } ?? measured
        }
    }
}

/// The walk up the tree the geometry check uses.
extension Dictionary where Key == Int, Value == SidecarView {
    /// The ancestors of `view`, nearest first.
    func ancestors(of view: SidecarView) -> [SidecarView] {
        var found: [SidecarView] = []
        var next = view.parent.flatMap { self[$0] }
        while let ancestor = next, found.count < count {
            found.append(ancestor)
            next = ancestor.parent.flatMap { self[$0] }
        }
        return found
    }
}

/// The values the geometry check holds a render to, from FabricUI's tokens (DESIGN.md 2.5).
package struct GeometrySpec: Sendable, Equatable {
    /// The toolbar band's height (`toolbarBand`).
    package let band: Double
    /// A toolbar item's height (`toolbarItem`).
    package let toolbarItem: Double
    /// The search field's narrowest and widest (`searchFieldWidth`).
    package let searchFieldWidths: ClosedRange<Double>
    /// The list pane width from which the search field starts at the list pane's trailing edge: a narrower pane leaves
    /// too little room for Back and Forward before it.
    package let searchFollowsListFrom: Double
    /// The traffic lights' centres from the left, close to zoom.
    package let trafficLightCentres: [Double]
    /// The traffic lights' centre from the top.
    package let trafficLightTop: Double
    /// The rail's width (`railWidth`).
    package let railWidth: Double
    /// A list row's pitch at the render's list size (`listRowPitch`).
    package let listRowPitch: Double
    /// The window width at and above which cards float (`narrowWidth`).
    package let narrowWidth: Double
    /// The card gutter while floating (`cardGutter`).
    package let cardGutter: Double
    /// A card header's height (`headerHeight`).
    package let headerHeight: Double
    /// The message avatar's side (`messageAvatar`).
    package let messageAvatar: Double
    /// The avatar's inset from the card (`messageMargin`).
    package let messageMargin: Double
    /// The text column's inset from the card (`messageMargin` + `messageAvatar` + `avatarToText`).
    package let textColumn: Double
    /// The parts beyond the shell's frame.
    package let parts: GeometryPartSpec
    /// The tolerance in points.
    package let tolerance: Double

    /// A spec from its values.
    package init(
        band: Double, toolbarItem: Double, searchFieldWidths: ClosedRange<Double>, searchFollowsListFrom: Double, trafficLightCentres: [Double],
        trafficLightTop: Double, railWidth: Double,
        listRowPitch: Double, narrowWidth: Double, cardGutter: Double, headerHeight: Double, messageAvatar: Double, messageMargin: Double,
        textColumn: Double, parts: GeometryPartSpec, tolerance: Double = 0.5
    ) {
        self.band = band
        self.toolbarItem = toolbarItem
        self.searchFieldWidths = searchFieldWidths
        self.searchFollowsListFrom = searchFollowsListFrom
        self.trafficLightCentres = trafficLightCentres
        self.trafficLightTop = trafficLightTop
        self.railWidth = railWidth
        self.listRowPitch = listRowPitch
        self.narrowWidth = narrowWidth
        self.cardGutter = cardGutter
        self.headerHeight = headerHeight
        self.messageAvatar = messageAvatar
        self.messageMargin = messageMargin
        self.textColumn = textColumn
        self.parts = parts
        self.tolerance = tolerance
    }
}
