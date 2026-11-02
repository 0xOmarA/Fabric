import FabricCore
import FabricPlatform
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The cross-process wakeups over `DistributedNotificationCenter` (backbone 2.5, F13, F-PN6): signals reach another
/// process (the agent role's side of the channel) and come back, in posting order, and an instance never receives
/// its own posts, which its process's loopback delivers. Each test uses a namespace of its own, so no other process
/// and no concurrent test observes or posts its signals.
@Suite(.scratchDirectory)
struct DistributedProcessSignalsTests {
    /// Every signal posted by one instance reaches another instance's stream in posting order, and the posting
    /// instance's own stream receives none of them.
    @Test func signalsReachAnotherInstanceInOrderButNotThePoster() async throws {
        // Arrange
        let namespace = "app.fabric.test.signals." + UUID().uuidString
        let poster = DistributedProcessSignals(namespace: namespace)
        let receiver = DistributedProcessSignals(namespace: namespace)
        let received = receiver.incoming()
        let own = poster.incoming()
        let signals = try SignalSamples.all()

        // Act
        for signal in signals {
            poster.post(signal)
        }
        receiver.post(.accountsChanged)
        let atReceiver = await StreamCollection.collect(signals.count, from: received)
        let atPoster = await StreamCollection.collect(1, from: own)

        // Assert
        #expect(atReceiver == signals)
        #expect(atPoster == [.accountsChanged])
    }

    /// A process standing in for the agent role (a second OS process subscribing through the same adapter the agent
    /// role uses) receives every signal the parent posts, with its account, in order, and its answer
    /// `agentStatusChanged` reaches the parent. Each side confirms its observers with the notification daemon before
    /// the other relies on them (`SignalEcho.confirmObserving`), so the parent hears the child's confirmation round and
    /// then its answer. The launchd-spawned variant is the platform suite's PN-P4.
    @Test func processSignalsReachAgentRole() async throws {
        // Arrange
        let namespace = "app.fabric.test.signals." + UUID().uuidString
        let folder = try TestScratch.newFolder(named: "agent")
        let parent = DistributedProcessSignals(namespace: namespace)
        let answers = parent.incoming()
        let parentConfirmation = try await SignalEcho.confirmObserving(answers, namespace: namespace)
        let child = try PlatformChild.start(.signalEcho, folder: folder, namespace: namespace)
        _ = try await child.marker(SignalEcho.readyMarker)
        let signals = try SignalSamples.all()

        // Act
        for signal in signals {
            parent.post(signal)
        }
        let fromChild = await StreamCollection.collect(signals.count + 1, from: answers)
        let written = try await child.marker(SignalEcho.receivedMarker)
        await child.finish()

        // Assert
        #expect(parentConfirmation == signals)
        #expect(SignalEcho.decode(written) == signals)
        #expect(fromChild == signals + [.agentStatusChanged])
    }
}

/// The record format of the signal echo child: one wire name and object per line, under a fixed format.
enum SignalEcho {
    /// Written once the child observes.
    static let readyMarker = "signals-ready"
    /// Written with every signal received, after the terminator.
    static let receivedMarker = "signals-received"
    /// The last signal the parent posts.
    static let terminator = ProcessSignal.logExportRequested
    /// The format of the record.
    static let format = SignalWireFormat(namespace: "record")
    /// The sender written into the record.
    static let sender = SignalSender.random()

    /// The record of `signals`.
    static func encode(_ signals: [ProcessSignal]) -> String {
        signals.map { signal in
            let wire = format.encode(signal, from: sender)
            return wire.name + " " + wire.object
        }.joined(separator: "\n")
    }

    /// Waits until every observer behind `incoming` is registered with the notification daemon, and returns what the
    /// confirmation delivered: a second instance in this process posts each sample once, and the stream receives all
    /// of them. An observer's registration travels this process's one connection to the daemon ahead of these posts,
    /// so once they arrive no post of another process can miss an observer; without this, a post that the daemon
    /// handles before a registration still in flight is lost to that observer.
    static func confirmObserving(_ incoming: TrackedStream<ProcessSignal>, namespace: String) async throws -> [ProcessSignal] {
        let probe = DistributedProcessSignals(namespace: namespace)
        let samples = try SignalSamples.all()
        for sample in samples {
            probe.post(sample)
        }
        return await StreamCollection.collect(samples.count, from: incoming)
    }

    /// The signals of a record.
    static func decode(_ record: String) -> [ProcessSignal] {
        record.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, case .signal(let signal, _) = format.decode(name: parts[0], object: parts[1]) else {
                return nil
            }
            return signal
        }
    }
}
