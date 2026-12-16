import AppKit
import FabricComponents
import FabricTestViews
import SwiftUI
import Testing

/// Exercises the shared device card in its first read, refusal, and selection states.
@MainActor
struct DeviceSettingsGalleryTests {
    /// Every display environment keeps the listed and loading rows on the same measure.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func deviceCardsKeepTheirRowMeasure(appearance: ComponentGalleryAppearance) throws {
        let native = try #require(NSAppearance(named: appearance.appearance))

        var heights: [State: CGFloat] = [:]
        for state in State.allCases {
            let sample = NSHostingController(rootView: Sample(state: state))
            sample.view.appearance = native
            let size = sample.sizeThatFits(in: CGSize(width: 496, height: 500))
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in sample.view })
            try GalleryOutput.devices.save(bitmap, as: "\(state)-\(appearance)")
            heights[state] = size.height
        }

        #expect(heights[.loading] == heights[.listed])
        #expect(heights[.refused] == 64)
    }

    /// Transitional and selected presentations within the same component.
    private enum State: CaseIterable, Hashable {
        /// The initial read.
        case loading
        /// A read failure.
        case refused
        /// Two devices, one selected.
        case listed
    }

    /// Supplies the device facts and role inks without a live account.
    private struct Sample: View {
        /// The selected gallery state.
        let state: State

        var body: some View {
            let ink = Color(nsColor: .separatorColor)
            DeviceListFrame(fill: Color(nsColor: .windowBackgroundColor), border: ink) {
                switch state {
                case .loading:
                    DeviceListFrame<EmptyView>.skeleton(.gray)
                    DeviceListFrame<EmptyView>.separator(ink)
                    DeviceListFrame<EmptyView>.skeleton(.gray)
                case .refused:
                    DeviceListFrame<EmptyView>.refusal { Text("Fabric couldn't load your devices.") }
                case .listed:
                    device("Example Mac", detail: "This Mac", selected: false)
                    DeviceListFrame<EmptyView>.separator(ink)
                    device("Personal iPhone", detail: "Last seen yesterday", selected: true)
                }
            }
        }

        /// Uses the same selected plate and identity labels as the live Devices pane.
        private func device(_ name: String, detail: String, selected: Bool) -> some View {
            SecurityDeviceLabel(
                name: name, detail: detail,
                glyph: NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil),
                seal: NSImage(systemSymbolName: "checkmark.seal.fill", accessibilityDescription: nil), verifiedHelp: "Verified",
                nameFont: .system(size: 14, weight: .semibold), detailFont: .system(size: 13),
                ink: .init(name: selected ? .white : .primary, detail: selected ? .white : .secondary, tile: .clear, seal: selected ? .white : .blue)
            )
            .background(SettingsRowPlateHost(variant: .securityDevice, state: .pick(chosen: selected, hovered: false),
                                            palette: .init(hover: .clear, selected: .systemBlue)))
        }
    }
}
