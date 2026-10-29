package import FabricCore
internal import Foundation

/// The system's memory-pressure events as a stream for `MediaRepository.run(memoryPressure:)` (ES 1.5.3:
/// purge decoded images to 25% on a warning and to nothing on a critical event).
///
/// The stream is a `TrackedStream`, so the repository's purge loop parks as a tracked wait and a manual clock sees it
/// idle (backbone 3.7). The dispatch source lives as long as the stream: it is cancelled when the consumer stops
/// iterating. Its event handler is the one system callback here; it is allowlisted for lint L23 because an event is an
/// outside stimulus that wakes the tracked consumer, not a wait of its own.
///
/// ```swift
/// await repository.run(memoryPressure: MemoryPressureFeed.system())
/// ```
package enum MemoryPressureFeed {
    /// The events of this process's memory-pressure dispatch source.
    package static func system() -> TrackedStream<MemoryPressure> {
        let pressure = TrackedStream<MemoryPressure>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let continuation = pressure.continuation
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak source] in
            guard let event = source?.data else {
                return
            }
            continuation.yield(event.contains(.critical) ? .critical : .warning)
        }
        continuation.onTermination = { _ in
            source.cancel()
        }
        source.activate()
        return pressure.stream
    }

    /// A stream that has already ended: a repository composed without the system's events (a test, a tool) never
    /// purges on pressure, and its purge loop ends at once.
    package static func none() -> TrackedStream<MemoryPressure> {
        let pressure = TrackedStream<MemoryPressure>.makeStream()
        pressure.continuation.finish()
        return pressure.stream
    }
}
