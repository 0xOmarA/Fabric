package import FabricCore
package import FabricRuntime

/// Where the attention publisher hands its facts (ES 1.8.12): the runtime's mutex-guarded `AttentionSource`, which
/// every commit context reads at `BEGIN`, and the receipt gate's driver, which re-evaluates on every change.
///
/// A protocol so the composition root wires both and a test records what was published.
package protocol AttentionSink: AnyObject {
    /// Takes newly published facts.
    func publish(_ facts: AttentionFacts)
}

/// The runtime's attention source takes the publisher's facts as they are.
extension AttentionSource: AttentionSink {}

/// The receipt gate's driver re-evaluates on every published fact.
extension ReceiptGateDriver: AttentionSink {
    /// Hands the facts to the driver's evaluation loop.
    package func publish(_ facts: AttentionFacts) {
        factsChanged(facts)
    }
}

/// Several sinks fed with the same facts, in order: the composition root's one sink for the publisher.
///
/// ```swift
/// let sink = AttentionFanOut([attentionSource, receiptGateDriver])
/// ```
package final class AttentionFanOut: AttentionSink {
    /// The sinks, in the order they receive each publication.
    private let sinks: [any AttentionSink]

    /// A fan-out over `sinks`.
    package init(_ sinks: [any AttentionSink]) {
        self.sinks = sinks
    }

    /// Hands `facts` to every sink.
    package func publish(_ facts: AttentionFacts) {
        for sink in sinks {
            sink.publish(facts)
        }
    }
}
