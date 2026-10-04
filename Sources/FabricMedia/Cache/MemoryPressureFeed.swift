internal import Foundation

/// The system's memory-pressure events as a stream for `MediaRepository.run(memoryPressure:)` (ES 1.5.3:
/// purge decoded images to 25% on a warning and to nothing on a critical event).
///
/// The dispatch source lives as long as the stream: it is cancelled when the consumer stops iterating.
///
/// ```swift
/// await repository.run(memoryPressure: MemoryPressureFeed.system())
/// ```
package enum MemoryPressureFeed {
    /// The events of this process's memory-pressure dispatch source.
    package static func system() -> AsyncStream<MemoryPressure> {
        let (stream, continuation) = AsyncStream.makeStream(of: MemoryPressure.self, bufferingPolicy: .bufferingNewest(4))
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
        return stream
    }
}
