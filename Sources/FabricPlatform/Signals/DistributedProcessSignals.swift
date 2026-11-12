package import FabricCore
package import FabricStore
package import Foundation
internal import Synchronization
internal import os

/// The cross-process wakeups of backbone 2.5 over `DistributedNotificationCenter` (F13, F-PN6): every post goes to
/// every Fabric process of this user and channel, delivered at once even to a process whose delivery AppKit
/// suspended (`deliverImmediately`), and `incoming()` yields the signals other instances posted.
///
/// A post from this instance is not yielded back to it: the process's `LoopbackSignals` already delivers its own
/// posts to its own subscribers, so yielding them here would deliver them twice. Observers are registered on a
/// private serial `OperationQueue`, never on the main run loop, so signals arrive in posting order and also in a
/// process whose main thread runs no run loop (the test host, tests); each delivery runs inside an
/// `autoreleasepool`, as every callback of the headless role must (backbone 6.4, PN 1.2.4).
///
/// ```swift
/// let signals = LoopbackSignals(platform: DistributedProcessSignals())
/// let platform = signals.platformIncoming()
/// group.addTask { await signals.forwardPlatform(platform) }
/// signals.post(.accountsChanged)
/// ```
package final class DistributedProcessSignals: ProcessSignals {
    /// The wire format under this channel's namespace.
    private let format: SignalWireFormat
    /// This instance, so its own posts can be dropped.
    private let sender: SignalSender

    /// Signals of the running channel (`BuildIdentity.bundleIdentifier`), or of `namespace` in a test.
    package init(namespace: String = BuildIdentity.bundleIdentifier) {
        format = SignalWireFormat(namespace: namespace)
        sender = .random()
    }

    /// The namespace of the roles running on `root`: the channel's (`BuildIdentity.bundleIdentifier`) on the channel's
    /// data root (`nil`), and on a suite bundle's own data root the channel's followed by `.root.` and a digest of the
    /// root's path, so suite runs on one Mac that share a bundle identifier never wake each other or the channel's roles.
    package static func namespace(root: URL?) -> String {
        guard let root else {
            return BuildIdentity.bundleIdentifier
        }
        var digest: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in root.standardizedFileURL.path(percentEncoded: false).utf8 {
            digest = (digest ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        let hex = String(digest, radix: 16)
        return BuildIdentity.bundleIdentifier + ".root." + String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// Posts `signal` to every other Fabric process of the channel.
    package func post(_ signal: ProcessSignal) {
        let wire = format.encode(signal, from: sender)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(wire.name), object: wire.object, userInfo: nil, deliverImmediately: true)
    }

    /// The signals other instances post from now on, in arrival order; the observers go when the stream ends.
    package func incoming() -> TrackedStream<ProcessSignal> {
        let pair = TrackedStream<ProcessSignal>.makeStream(bufferingPolicy: .unbounded)
        let registration = SignalObservation(format: format, own: sender, continuation: pair.continuation)
        pair.continuation.onTermination = { _ in registration.cancel() }
        return pair.stream
    }
}

/// The observers of one `incoming()` stream: one per signal name, on one serial queue, removed when the stream ends.
final class SignalObservation: Sendable {
    /// The observer tokens while the stream lives; empty once cancelled.
    private let tokens: Mutex<[any NSObjectProtocol]>

    /// Registers observers for every signal name of `format`, yielding to `continuation` the signals not posted by
    /// `own`.
    init(format: SignalWireFormat, own: SignalSender, continuation: TrackedStream<ProcessSignal>.Continuation) {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = format.namespace + ".signals"
        let center = DistributedNotificationCenter.default()
        var registered: [any NSObjectProtocol] = []
        for name in format.observedNames {
            registered.append(
                center.addObserver(forName: Notification.Name(name), object: nil, queue: queue) { notification in
                    autoreleasepool {
                        Self.deliver(notification, format: format, own: own, to: continuation)
                    }
                })
        }
        tokens = Mutex(registered)
    }

    /// Removes every observer; later calls do nothing.
    func cancel() {
        tokens.withLock { tokens in
            let center = DistributedNotificationCenter.default()
            for token in tokens {
                center.removeObserver(token)
            }
            tokens = []
        }
    }

    /// Removes the observers if the stream never ended.
    deinit {
        cancel()
    }

    /// Yields the signal `notification` carries unless this instance posted it.
    private static func deliver(
        _ notification: Notification, format: SignalWireFormat, own: SignalSender, to continuation: TrackedStream<ProcessSignal>.Continuation
    ) {
        guard let object = notification.object as? String else {
            Log.platform.debug("ignored a distributed notification without an object string")
            return
        }
        switch format.decode(name: notification.name.rawValue, object: object) {
        case .signal(let signal, let sender) where sender != own:
            continuation.yield(signal)
        case .signal:
            break
        case .notASignal, .malformed:
            Log.platform.debug("ignored a distributed notification that is not a signal of this build")
        }
    }
}
