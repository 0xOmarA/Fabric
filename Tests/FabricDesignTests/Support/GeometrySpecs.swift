import FabricTestHarness
import FabricUI
import Foundation

/// The geometry check's values from FabricUI's `FabricMetric` (DESIGN.md 5.5: "against FabricMetric, never a second
/// copy of a token"), and the system's traffic-light positions under the compact toolbar that 5.5 states.
enum GeometrySpecs {
    /// The traffic lights' centres from the left under the compact toolbar (5.5).
    static let trafficLightCentres: [Double] = [19, 42, 65]
    /// Their centre from the top (5.5).
    static let trafficLightTop: Double = 20

    /// The spec for `sidecar`'s render: the medium list size of set A (sets F vary it and name the size in their
    /// variant), the floating layout only where `ShellLayout.floatingAllowed` permits it.
    static func fabric(for sidecar: RenderSidecar) -> GeometrySpec {
        let size = listSize(of: sidecar.render.variant)
        let margin = Double(FabricMetric[.messageMargin])
        let avatar = Double(FabricMetric[.messageAvatar])
        return GeometrySpec(
            band: Double(FabricMetric[.toolbarBand]), toolbarItem: Double(FabricMetric[.toolbarItem]), searchFieldWidth: Double(FabricMetric.searchFieldWidth),
            trafficLightCentres: trafficLightCentres, trafficLightTop: trafficLightTop, railWidth: Double(FabricMetric[.railWidth]),
            listRowPitch: Double(FabricMetric.listValue(.listRowPitch, size)),
            narrowWidth: ShellLayout.floatingAllowed ? Double(FabricMetric[.narrowWidth]) : .infinity, cardGutter: Double(FabricMetric[.cardGutter]),
            headerHeight: Double(FabricMetric[.headerHeight]), messageAvatar: avatar, messageMargin: margin,
            textColumn: margin + avatar + Double(FabricMetric[.avatarToText]))
    }

    /// The list size a render's variant names (`list-small`, `list-large`), medium otherwise.
    static func listSize(of variant: String?) -> ListSize {
        switch variant {
        case "list-small": .small
        case "list-large": .large
        default: .medium
        }
    }
}
