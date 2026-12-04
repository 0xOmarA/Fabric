package import AppKit

/// The one row plate.
package class Plate: NSView {}

/// A plate's highlight, drawn only inside it.
final class PlateHighlight: CALayer {}

/// Not a view: a value the plate reads.
final class PlateModel {}
