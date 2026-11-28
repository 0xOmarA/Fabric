internal import AppKit
package import FabricComponents

/// The neutral Mentions field uses the same C38 content stack as the sidebar's other empty scopes.
@MainActor
package enum SidebarActivityState {
    /// The full Mentions empty state with the rail's at symbol and a neutral palette.
    package static func empty(title: String, body: String, appearance: DesignAppearance) -> ContentStateView {
        let image = FabricSymbol.image(SymbolUse(.at, MetricToken.listEmptySymbol.numbers[0])) ?? NSImage()
        let mark = NSImageView(image: image)
        mark.contentTintColor = FabricColor.color(.fixed(.metaText), contrast: ContrastSetting(appearance))
        let heading = stateLabel(title, role: .listEmptyTitle, colour: .fixed(.nameText), appearance: appearance, lines: 1)
        let detail = stateLabel(ContentStateView.keepingLastWordsTogether(body), role: .listEmptyBody, colour: .fixed(.metaText), appearance: appearance)
        return ContentStateView(placement: .sidebar, spokenText: title + ", " + body, illustration: mark, heading: heading, details: [detail])
    }
}
