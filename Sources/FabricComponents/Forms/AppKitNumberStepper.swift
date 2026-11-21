package import AppKit

/// The C66 native stepper attached to a validated number field. It keeps the field and the arrows in sync.
package final class AppKitNumberStepper: NSStepper {
    /// The form's text-change handler.
    private let change: (String) -> Void
    /// The permitted values in the current room.
    private let range: ClosedRange<Int64>

    /// Makes an integer stepper with no wrap at either bound.
    package init(label: String, range: ClosedRange<Int64>, value: String, change: @escaping (String) -> Void) {
        self.range = range
        self.change = change
        super.init(frame: .zero)
        minValue = Double(range.lowerBound)
        maxValue = Double(range.upperBound)
        increment = 1
        valueWraps = false
        setAccessibilityLabel(label)
        target = self
        action = #selector(stepped)
        setContentHuggingPriority(.required, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
        update(from: value)
    }

    /// This accessory is attached to a live field.
    package required init?(coder: NSCoder) { nil }

    /// Matches an in-range typed value so the next click continues from it.
    package func update(from text: String) {
        if let number = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)), range.contains(number) {
            doubleValue = Double(number)
        }
    }

    /// Writes the stepped integer through the same validation as typing.
    @objc private func stepped() {
        if let level = Int64(exactly: doubleValue), range.contains(level) {
            change(String(level))
        }
    }
}
