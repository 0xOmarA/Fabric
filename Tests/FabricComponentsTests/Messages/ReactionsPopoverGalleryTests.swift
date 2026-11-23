import AppKit
import FabricComponents
import FabricTestTime
import Testing

/// C66's known count, person results, and unavailable state share the same compact list.
@MainActor
struct ReactionsPopoverGalleryTests {
    /// The reading, resolved, and unavailable rows keep the same title and group origin.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theGroupStaysAtTheTopWhilePeopleAreRead(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let variant = CompactListRowVariant.reaction(scroller: 15)
        let list = ReactionsPopoverView(
            title: "Reactions", font: .systemFont(ofSize: 13.5, weight: .semibold), ink: .labelColor,
            variant: variant, loadingLabel: "Loading") { _ in .secondaryLabelColor }
        let group = CompactListRowView(variant: variant, role: .group, spoken: "Party popper, 2")
        group.title.stringValue = "🎉  Party popper"
        group.detail.stringValue = "2"
        group.detail.alignment = .right
        let headings: [ReactionsPopoverView.Row] = [.init(view: group, startsGroup: true)]
        let person = CompactListRowView(variant: variant, spoken: "Tern, 9:15")
        person.title.stringValue = "Tern"
        person.detail.stringValue = "9:15"
        person.detail.alignment = .right
        let secondPerson = CompactListRowView(variant: variant, spoken: "Wren, 9:17")
        secondPerson.title.stringValue = "Wren"
        secondPerson.detail.stringValue = "9:17"
        secondPerson.detail.alignment = .right
        let notice = CompactListRowView(variant: variant, role: .notice, spoken: "The people could not be loaded.")
        notice.title.stringValue = "The people could not be loaded."
        notice.detail.isHidden = true

        // Act
        let reading = list.show(headings)
        let scroll = try #require(list.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)
        let title = try #require(list.subviews.compactMap { $0 as? NSTextField }.first)
        let firstOrigin = group.frame.origin
        try Self.capture(list, in: appearance, state: "reading")
        let loaded = list.show(headings + [.init(view: person), .init(view: secondPerson)])
        let loadedOrigin = group.frame.origin
        try Self.capture(list, in: appearance, state: "loaded")
        let unavailable = list.show(headings + [.init(view: notice)])
        try Self.capture(list, in: appearance, state: "unavailable")

        // Assert
        #expect(reading == CGSize(width: 300, height: 72))
        #expect(loaded == CGSize(width: 300, height: 128))
        #expect(unavailable == CGSize(width: 300, height: 100))
        #expect(firstOrigin == .zero && loadedOrigin == firstOrigin && group.frame.origin == firstOrigin)
        #expect(title.frame.minY >= 4 && title.frame.maxY <= scroll.frame.minY - 4)
        #expect(notice.title.frame.width >= notice.title.intrinsicContentSize.width)
        #expect(document.subviews.last === notice)
        #expect(!document.subviews.contains { $0 === person })
    }

    /// A slow read has real headings first, then one accessible skeleton until its people arrive.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func readingShowsMeasuredPlaceholdersAfterTheGracePeriod(appearance: ComponentGalleryAppearance) async throws {
        // Arrange
        let variant = CompactListRowVariant.reaction(scroller: 15)
        let list = ReactionsPopoverView(
            title: "Reactions", font: .systemFont(ofSize: 13.5, weight: .semibold), ink: .labelColor,
            variant: variant, loadingLabel: "Loading") { _ in .secondaryLabelColor.withAlphaComponent(0.32) }
        let group = CompactListRowView(variant: variant, role: .group, spoken: "Party popper, 2")
        group.title.stringValue = "🎉  Party popper"
        group.detail.stringValue = "2"
        group.detail.alignment = .right
        let headings: [ReactionsPopoverView.Row] = [.init(view: group, startsGroup: true)]
        let person = CompactListRowView(variant: variant, spoken: "Tern, 9:15")
        person.title.stringValue = "Tern"
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .milliseconds(150))
        let sizes = AsyncStream<CGSize>.makeStream()
        list.sizeChanged = { sizes.continuation.yield($0) }
        var changes = sizes.stream.makeAsyncIterator()
        let scroll = try #require(list.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)

        // Act
        list.beginReading(headings) { try await clock.sleep(until: deadline, tolerance: nil) }
        let initial = await changes.next()
        await clock.sleepers(atLeast: 1)
        await clock.advance(by: .milliseconds(149))
        let rowsBeforeDelay = document.subviews.count
        await clock.advance(by: .milliseconds(1))
        let withLoading = await changes.next()
        let waiting = try #require(document.subviews.last as? SkeletonPlaceholderView)
        try Self.capture(list, in: appearance, state: "slow-read")
        let loaded = list.show(headings + [.init(view: person)])
        sizes.continuation.finish()

        // Assert
        #expect(initial == CGSize(width: 300, height: 72) && rowsBeforeDelay == 1)
        #expect(withLoading == CGSize(width: 300, height: 100) && loaded == withLoading)
        #expect(waiting.accessibilityLabel() == "Loading" && waiting.placeholderLayers.count == 2)
        #expect(group.frame.origin == .zero && document.subviews.last === person)
        #expect(!document.subviews.contains { $0 === waiting })
    }

    /// Draws the native popover content against its opaque gallery surface.
    private static func capture(_ list: ReactionsPopoverView, in appearance: ComponentGalleryAppearance, state: String) throws {
        let size = list.frame.size
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(CGRect(origin: .zero, size: size))
            panel.contentViewMargins = .zero
            list.frame.origin = .zero
            panel.addSubview(list)
            return panel
        })
        try MessageGalleryPictures.save(bitmap, as: "reactions-popover-\(state)-\(appearance)")
    }
}
