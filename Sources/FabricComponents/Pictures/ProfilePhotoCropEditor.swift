package import AppKit
package import SwiftUI

/// Localised accessibility names for the profile photo crop surface and its zoom control.
package struct ProfilePhotoCropCopy {
    /// The crop surface's adjustable element.
    package let position: String
    /// The zoom slider.
    package let zoom: String
    /// Moves the photo up.
    package let up: String
    /// Moves the photo down.
    package let down: String
    /// Moves the photo to the left.
    package let left: String
    /// Moves the photo to the right.
    package let right: String

    /// Names the crop surface, slider and directional actions.
    package init(position: String, zoom: String, up: String, down: String, left: String, right: String) {
        self.position = position
        self.zoom = zoom
        self.up = up
        self.down = down
        self.left = left
        self.right = right
    }
}

/// The photo sheet's circular crop editor with its native zoom and keyboard and VoiceOver movement.
package struct ProfilePhotoCropEditor: View {
    /// The diameter specified for the circular crop in DESIGN 3.24.2.
    nonisolated package static let viewportSide: CGFloat = 200
    /// Space between the crop and its native zoom slider.
    private static let spacing: CGFloat = 16
    /// The distance each arrow press moves the picture.
    private static let keyStep: CGFloat = 8
    /// The change in zoom for an accessibility adjustment.
    private static let zoomStep: CGFloat = 0.25

    /// The loaded photo in its display orientation.
    private let image: CGImage
    /// The size at the current zoom.
    private let size: CGSize
    /// The offset from the center of the crop.
    private let offset: CGSize
    /// The host constrains the zoom to the offered range.
    @Binding private var zoom: CGFloat
    /// The supported zoom range.
    private let zooms: ClosedRange<CGFloat>
    /// Labels for the crop's accessibility controls.
    private let copy: ProfilePhotoCropCopy
    /// Moves the photo by a relative distance in points.
    private let move: (CGSize) -> Void
    /// The drag under way, applied as it moves.
    @State private var dragged = CGSize.zero
    /// The hands over the picture, shown through the system cursor.
    @State private var own = CropCursor()
    /// A test's cursor, or nil for the crop's own.
    @Environment(\.cropCursor) private var shared

    /// Displays and adjusts an existing draft crop; the caller keeps its offset and upload data.
    package init(image: CGImage, size: CGSize, offset: CGSize, zoom: Binding<CGFloat>, zooms: ClosedRange<CGFloat>,
                 copy: ProfilePhotoCropCopy, move: @escaping (CGSize) -> Void) {
        self.image = image
        self.size = size
        self.offset = offset
        _zoom = zoom
        self.zooms = zooms
        self.copy = copy
        self.move = move
    }

    /// Keeps the crop and the zoom slider at a fixed measure within the sheet.
    package var body: some View {
        VStack(spacing: Self.spacing) {
            picture
            Slider(value: $zoom, in: zooms) { Text(copy.zoom) }
                .frame(width: Self.viewportSide)
                .accessibilityLabel(copy.zoom)
        }
        .frame(maxWidth: .infinity)
    }

    /// The picture in its circle, moved by a drag and by the arrow keys.
    private var picture: some View {
        Image(nsImage: NSImage(cgImage: image, size: size))
            .resizable()
            .frame(width: size.width, height: size.height)
            .offset(x: offset.width, y: offset.height)
            .frame(width: Self.viewportSide, height: Self.viewportSide)
            .clipShape(Circle())
            .overlay {
                Circle().strokeBorder(.white, lineWidth: 1)
                Circle().inset(by: 1).strokeBorder(.black, lineWidth: 1)
            }
            .contentShape(Circle())
            // The open hand over the picture, the closed one while it is dragged (B-99), set from the region's own
            // tracking events as the Settings controls set their hand: a cursor rect under the SwiftUI host showed the arrow.
            .overlay(
                ControlHoverRegion(enabled: true) { over, _ in
                    (shared ?? own).pointer(over: over)
                })
            .gesture(
                // The picture follows from the first point the pointer moves, never after a 10 pt dead zone (B-99).
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        (shared ?? own).dragMoved()
                        move(CGSize(width: drag.translation.width - dragged.width, height: drag.translation.height - dragged.height))
                        dragged = drag.translation
                    }
                    .onEnded { _ in
                        dragged = .zero
                        (shared ?? own).dragEnded()
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(copy.position)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: zoom += Self.zoomStep
                case .decrement: zoom -= Self.zoomStep
                @unknown default: break
                }
            }
            // VoiceOver's adjust zooms; these move the picture as the arrow keys do, so a VoiceOver user can save a crop
            // other than the centred one without relying on keyboard focus following the VoiceOver cursor.
            .accessibilityAction(named: copy.up) { move(CGSize(width: 0, height: -Self.keyStep)) }
            .accessibilityAction(named: copy.down) { move(CGSize(width: 0, height: Self.keyStep)) }
            .accessibilityAction(named: copy.left) { move(CGSize(width: -Self.keyStep, height: 0)) }
            .accessibilityAction(named: copy.right) { move(CGSize(width: Self.keyStep, height: 0)) }
            .focusable()
            .onMoveCommand { direction in
                switch direction {
                case .left: move(CGSize(width: -Self.keyStep, height: 0))
                case .right: move(CGSize(width: Self.keyStep, height: 0))
                case .up: move(CGSize(width: 0, height: -Self.keyStep))
                case .down: move(CGSize(width: 0, height: Self.keyStep))
                @unknown default: break
                }
            }
    }
}

/// The cursor the photo crop shows its hands through (B-99): `show` sets the system cursor, and a test replaces it to
/// read the shapes, so no test sets the real one.
@MainActor
package final class CropCursor {
    /// Shows a cursor.
    package var show: (NSCursor) -> Void = { $0.set() }
    /// Whether the pointer is over the picture, as its tracking region last told.
    private var over = false
    /// Whether a drag of the picture is under way.
    private var dragging = false

    /// A cursor showing through the system.
    package init() {}

    /// The pointer came over the picture or left it: the open hand over it, the arrow off it; a drag keeps its closed
    /// hand until it ends.
    package func pointer(over: Bool) {
        self.over = over
        if !dragging {
            show(over ? .openHand : .arrow)
        }
    }

    /// The drag moved the picture: the closed hand from its first point.
    package func dragMoved() {
        guard !dragging else {
            return
        }
        dragging = true
        show(.closedHand)
    }

    /// The drag ended: the open hand while the pointer is still over the picture, else the arrow.
    package func dragEnded() {
        dragging = false
        show(over ? .openHand : .arrow)
    }
}

/// The cursor of the photo crop.
extension EnvironmentValues {
    /// The cursor the photo crop shows its open and closed hand through: a test's recorder, or nil for the crop's own.
    @Entry package var cropCursor: CropCursor? = nil
}
