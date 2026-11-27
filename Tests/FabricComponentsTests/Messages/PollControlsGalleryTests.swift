import AppKit
import FabricComponents
import Testing

/// Active and ended polls share the same row geometry and input roles.
@MainActor
struct PollControlsGalleryTests {
    /// B-102: an answer that a press can vote shows a face under the pointer; one only displayed never does.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aVotableAnswerShowsAHoverFace(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let frame = CGRect(x: 0, y: 0, width: 240, height: 32)
        let button = PollOptionButton(frame: frame)
        let control = { (state: PollOptionControl.State) in
            PollOptionControl(answer: "tue", frame: frame, label: "Tuesday morning", chosen: false, state: state, kind: .radio, result: nil)
        }
        button.show(control(.pressable))

        // Act
        let rest = try #require(ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in button })
        button.hovered = true
        let hover = try #require(ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in button })
        button.show(control(.disabled))
        let shown = try #require(ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in button })
        let middle = { (bitmap: NSBitmapImageRep) in bitmap.colorAt(x: 240, y: 32)?.usingColorSpace(.deviceRGB) }

        // Assert
        #expect(middle(rest) != nil && middle(hover) != middle(rest))
        #expect(middle(shown) == middle(rest))
    }

    /// A narrow ended poll gives both similar answers their own readable measure.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func endedAnswersKeepTheWordsAboveTheirResults(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let titles = [
            "Approve the accessibility review after its second pass",
            "Approve the typography review after its second pass",
        ]
        let font = NSFont.systemFont(ofSize: 15, weight: .bold)
        let width: CGFloat = 212
        let resultWidth: CGFloat = 74
        let host = NSStackView()
        host.orientation = .vertical
        host.alignment = .leading
        host.spacing = 4

        // Act
        let options = titles.enumerated().map { index, title in
            let layout = PollResultLayout(
                text: title, font: font, width: width, ornaments: resultWidth, showsChoice: true, winner: true, preservesLabel: true)
            let root = NSView(frame: CGRect(x: 0, y: 0, width: width, height: layout.height))
            for (index, words) in layout.words.enumerated() {
                let frame = layout.frame(ofLine: index)
                let label = NSTextField(labelWithString: words)
                label.font = font
                label.frame = CGRect(x: frame.minX, y: layout.height - frame.maxY, width: frame.width, height: frame.height)
                root.addSubview(label)
            }
            let votes = NSTextField(labelWithString: "★    3")
            votes.frame = CGRect(x: width - resultWidth, y: layout.height - layout.marksMidY - 8, width: resultWidth - 8, height: 16)
            root.addSubview(votes)
            let option = PollOptionButton(frame: root.bounds)
            option.show(.init(answer: String(index), frame: root.bounds, label: title, chosen: index == 0, state: .disabled, kind: .radio, result: "3 votes"))
            root.addSubview(option)
            root.widthAnchor.constraint(equalToConstant: width).isActive = true
            root.heightAnchor.constraint(equalToConstant: layout.height).isActive = true
            host.addArrangedSubview(root)
            return (layout, option)
        }
        let bitmap = try #require(ComponentGallery.bitmap(size: host.fittingSize, appearance: appearance) { _ in host })

        // Assert
        #expect(options.allSatisfy { $0.0.label.width == 196 && $0.0.label.maxY < $0.0.marksMidY })
        #expect(options.map { $0.0.words.joined(separator: " ") } == titles)
        #expect(options.allSatisfy { !$0.1.isEnabled && !$0.1.acceptsFirstMouse(for: nil) })
        #expect(options.map { $0.1.accessibilityLabel() } == titles.map(Optional.some))
        try TranscriptOverlayGalleryTests.write(bitmap, name: "poll-ended", appearance: appearance)
    }
}
