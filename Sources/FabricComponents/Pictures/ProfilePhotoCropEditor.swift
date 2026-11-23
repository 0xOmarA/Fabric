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
            Slider(value: $zoom, in: zooms)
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
            .contentShape(Circle())
            .gesture(
                DragGesture()
                    .onChanged { drag in
                        move(CGSize(width: drag.translation.width - dragged.width, height: drag.translation.height - dragged.height))
                        dragged = drag.translation
                    }
                    .onEnded { _ in dragged = .zero }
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
