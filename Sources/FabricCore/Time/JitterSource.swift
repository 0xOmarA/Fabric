/// The source of backoff jitter (backbone 4.6); tests fix it so delays are exact.
///
/// Moved from FabricWork to FabricCore (backbone 3.7, CR-W13-19) so the coordinator, the supervisor and the sync engine
/// can take one injected source instead of drawing `Jitter.random()` where a test cannot reach.
package struct JitterSource: Sendable {
    /// Draws one factor.
    private let draw: @Sendable () -> Jitter

    /// A source over a drawing function.
    package init(_ draw: @escaping @Sendable () -> Jitter) {
        self.draw = draw
    }

    /// Uniform in (0, 1], the production source.
    package static let random = JitterSource { Jitter.random() }

    /// Always 1: the full backoff delay.
    package static let none = JitterSource { Jitter.none }

    /// The next factor.
    package func next() -> Jitter {
        draw()
    }
}
