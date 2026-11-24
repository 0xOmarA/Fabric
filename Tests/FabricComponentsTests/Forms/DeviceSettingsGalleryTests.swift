import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Exercises the shared device card in its first read, refusal, and selection states.
@MainActor
struct DeviceSettingsGalleryTests {
    /// Every display environment keeps the listed and loading rows on the same measure.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func deviceCardsKeepTheirRowMeasure(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let folder = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: ".build/device-gallery")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let native = try #require(NSAppearance(named: appearance.appearance))

        // Act
        var heights: [State: CGFloat] = [:]
        for state in State.allCases {
            let sample = NSHostingController(rootView: Sample(state: state))
            sample.view.appearance = native
            let size = sample.sizeThatFits(in: CGSize(width: state == .narrowRequest ? 200 : 496, height: 500))
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in sample.view })
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: folder.appending(path: "\(state)-\(appearance).png"))
            heights[state] = size.height
        }

        // Assert
        #expect(heights[.loading] == heights[.listed])
        #expect(heights[.refused] == 64)
        #expect(heights[.narrowRequest] == 28)
        #expect(heights[.wideRequest] == 28)
    }

    /// Transitional and selected presentations within the same component.
    private enum State: CaseIterable, Hashable {
        /// The initial read.
        case loading
        /// A read failure.
        case refused
        /// Two devices, one selected.
        case listed
        /// An own-device request with limited room.
        case narrowRequest
        /// The same request at the natural width.
        case wideRequest
    }

    /// Supplies the device facts and role inks without a live account.
    private struct Sample: View {
        /// The selected gallery state.
        let state: State

        /// Shows the shared card or a request.
        var body: some View {
            switch state {
            case .loading, .refused, .listed:
                let ink = Color(nsColor: .separatorColor)
                DeviceListFrame(fill: Color(nsColor: .windowBackgroundColor), border: ink) {
                    switch state {
                    case .loading:
                        DeviceListFrame<EmptyView>.skeleton(.gray)
                        DeviceListFrame<EmptyView>.separator(ink)
                        DeviceListFrame<EmptyView>.skeleton(.gray)
                    case .refused:
                        DeviceListFrame<EmptyView>.refusal { Text("Fabric couldn't load your devices.") }
                    default:
                        device("Example Mac", detail: "This Mac", selected: false)
                        DeviceListFrame<EmptyView>.separator(ink)
                        device("Personal iPhone", detail: "Last seen yesterday", selected: true)
                    }
                }
            case .narrowRequest, .wideRequest:
                DeviceRequestLayout(
                    name: "An example device with a long name", subject: "“An example device with a long name”",
                    endings: [" wants to verify."], shortForms: ["Wants to verify."],
                    sentence: "An example device with a long name wants to verify.", help: "Verify the device",
                    glyph: NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil),
                    font: .system(size: 12.5), ink: .primary
                ) {
                    Button("Verify…") {}.controlSize(.small).fixedSize()
                }
                .frame(width: state == .narrowRequest ? 200 : 496)
                .background(Color(nsColor: .windowBackgroundColor))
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
