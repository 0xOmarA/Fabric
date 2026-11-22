import AppKit
import FabricComponents
import Testing

/// A conversation with no row to show says so in the middle of its transcript: its messages loading beside the kit's
/// arc, or why they could not be loaded with Retry. Nothing of it takes a click except Retry.
@MainActor
struct TranscriptLoadStateGalleryTests {
    /// Fails if the waiting line loses its arc or sentence, leaves the middle, or the failure loses its Retry, leaves the
    /// middle or spreads its sentence and Retry across the measure, at a narrow and a wide transcript.
    @Test(arguments: [300.0, 720.0], ComponentGalleryAppearance.allCases)
    func waitingAndFailureSayWhatHappensInTheMiddle(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: width, height: 240)
        let colours = DetailsGalleryPictures.palette(appearance)
        let state = TranscriptLoadStateView(font: .systemFont(ofSize: 13), ink: colours.ink, arcInk: { _ in colours.ink })
        state.frame.size = size
        let reason = NSTextField(wrappingLabelWithString: "Couldn't load messages.")
        reason.font = .systemFont(ofSize: 13)
        reason.textColor = colours.ink
        let retry = DetailsGalleryPictures.button("Try Again", ink: colours.ink)
        retry.setFrameSize(CGSize(width: 95, height: 22))
        var retries = 0
        let notice = InlineNoticeView(
            sentence: reason, tint: .secondaryLabelColor, placement: .retry, actions: [retry], showsMarker: true, retryAction: { retries += 1 })
        let hiddenAtFirst = state.isHidden
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        /// Asks the state, placed in `host`, for the view under `point` given in its own coordinates, as AppKit asks it.
        func hit(_ point: CGPoint) -> NSView? {
            host.addSubview(state)
            state.frame = host.bounds
            state.layoutSubtreeIfNeeded()
            return state.hitTest(state.convert(point, to: host))
        }

        // Act
        state.showWaiting("Loading messages…")
        let waiting = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(state, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(waiting, named: "transcript-loading-\(Int(width))", appearance: appearance)
        let arc = state.arc.frame
        let sentence = state.sentence.frame
        let waitingHit = hit(CGPoint(x: sentence.midX, y: sentence.midY))
        state.showFailure(notice)
        let failed = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(state, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(failed, named: "transcript-load-failed-\(Int(width))", appearance: appearance)
        let noticeFrame = notice.frame
        let retryCentre = notice.convert(CGPoint(x: retry.frame.midX, y: retry.frame.midY), to: state)
        let retryHit = hit(retryCentre)
        let outsideHit = hit(CGPoint(x: 2, y: 2))
        state.hide()

        // Assert
        #expect(hiddenAtFirst && state.isHidden && state.state == .hidden && state.notice == nil)
        #expect(arc.size == CGSize(width: 16, height: 16) && sentence.minX - arc.maxX == TranscriptLoadStateView.arcGap)
        #expect(abs((arc.minX + sentence.maxX) / 2 - size.width / 2) <= 1 && abs(arc.midY - size.height / 2) <= 1)
        #expect(abs(sentence.midY - arc.midY) <= 1 && sentence.width > 0 && waitingHit == nil)
        #expect(state.sentence.accessibilityLabel() == "Loading messages…" && !state.arc.isAccessibilityElement())
        #expect(noticeFrame.width <= min(size.width - 32, TranscriptLoadStateView.measure))
        #expect(notice.height(forWidth: noticeFrame.width - 1) > noticeFrame.height)
        #expect(abs(noticeFrame.midX - size.width / 2) <= 1 && abs(noticeFrame.midY - size.height / 2) <= 1)
        #expect(retryHit === retry || retryHit?.isDescendant(of: retry) == true)
        #expect(outsideHit == nil && retries == 0)
        #expect(waiting.pixelsWide == Int(width) * 2 && failed.pixelsWide == Int(width) * 2)
    }

    /// The Mentions list's first read in the sidebar's column: the arc and "Loading mentions…" fit inside it, centred.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theMentionsListSaysItIsLoading(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 260, height: 300)
        let colours = DetailsGalleryPictures.palette(appearance)
        let state = TranscriptLoadStateView(font: .systemFont(ofSize: 13), ink: colours.ink, arcInk: { _ in colours.ink })
        state.frame.size = size

        // Act
        state.showWaiting("Loading mentions…")
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(state, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(bitmap, named: "mentions-loading", appearance: appearance)

        // Assert
        #expect(state.state == .waiting && state.sentence.stringValue == "Loading mentions…")
        #expect(state.arc.frame.minX >= 16 && state.sentence.frame.maxX <= size.width - 16)
        #expect(abs((state.arc.frame.minX + state.sentence.frame.maxX) / 2 - size.width / 2) <= 1)
        #expect(state.sentence.frame.width >= state.sentence.fittingSize.width)
    }
}
