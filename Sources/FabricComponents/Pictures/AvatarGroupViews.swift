package import AppKit

/// A pair of diagonally stacked faces or a row of people overlapping from the leading end (C28 and C35).
open class PortraitPileView: ProgrammaticView {
    /// The share of a square each member of the diagonal stack occupies.
    package static let memberShare: CGFloat = 0.67
    /// The maximum number of faces in a horizontal pile.
    package static let maximum = 3
    /// How far adjacent faces overlap in the horizontal pile.
    package static let overlap: CGFloat = 5

    /// Places two members in a square with the trailing one on top.
    package init(first: AvatarFace, second: AvatarFace, side: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        first.frame.origin = CGPoint(x: 0, y: side - first.side)
        second.frame.origin = CGPoint(x: side - second.side, y: 0)
        addSubview(first)
        addSubview(second)
        clearOverlap(on: first, below: second, cut: PersonPictureTokens.markGap(side: side))
        setAccessibilityElement(false)
    }

    /// Places a short row of people with the leading one on top.
    package init(faces: [AvatarFace], side: CGFloat) {
        let visibleFaces = faces.prefix(Self.maximum)
        let step = side - Self.overlap
        let width = side + CGFloat(max(0, visibleFaces.count - 1)) * step
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: side))
        for (index, face) in visibleFaces.enumerated().reversed() {
            face.frame.origin = CGPoint(x: CGFloat(index) * step, y: 0)
            addSubview(face)
        }
        for (above, below) in zip(visibleFaces, visibleFaces.dropFirst()) {
            clearOverlap(on: below, below: above, cut: PersonPictureTokens.markGap(side: below.side))
        }
        setAccessibilityElement(false)
    }

    /// Masks an overlapping outline out of the portrait that lies underneath it.
    private func clearOverlap(on lower: AvatarFace, below upper: AvatarFace, cut: CGFloat) {
        let hole = upper.frame.offsetBy(dx: -lower.frame.minX, dy: -lower.frame.minY).insetBy(dx: -cut, dy: -cut)
        let mask = CAShapeLayer()
        let path = CGMutablePath()
        path.addRect(lower.bounds.insetBy(dx: -bounds.width, dy: -bounds.height))
        path.addPath(ComponentShapes.roundedRect(hole, radius: upper.cornerRadius + cut))
        mask.path = path
        mask.fillRule = .evenOdd
        lower.layer?.mask = mask
    }
}
