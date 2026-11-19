import Dispatch
import FabricStore

/// Every reader of an account's pool held on a read that waits, so any read the app starts meanwhile (the shown
/// conversation's facts among them) waits until `release()`: a store slow to answer, made by hand.
///
/// The pool hands its readers out in turn, so one read per reader, started while the scene is at rest and no read of
/// the app's own takes a turn between them, waits on each reader once.
@MainActor
final class HeldReaders {
    /// The holders' gate: each holder waits on it once.
    private let gate = DispatchSemaphore(value: 0)
    /// The holders, one per reader.
    private var holders: [Task<Void, Never>] = []

    /// Holds every reader of `pool`, once `scene` is at rest so the app reads nothing meanwhile (nil when it does not
    /// come to rest); returns once each holder waits on its reader.
    static func hold(_ pool: ReaderPool, in scene: AppScene) async -> HeldReaders? {
        guard await scene.rest() == .resting else {
            return nil
        }
        let held = HeldReaders()
        let (entries, entered) = AsyncStream.makeStream(of: Void.self)
        let gate = held.gate
        for _ in 0..<pool.connections {
            held.holders.append(
                Task.detached {
                    _ = try? await pool.read { _ in
                        entered.yield()
                        gate.wait()
                    }
                })
        }
        var waiting = 0
        for await _ in entries {
            waiting += 1
            if waiting == pool.connections {
                break
            }
        }
        return held
    }

    /// Lets every holder go and waits until each has ended.
    func release() async {
        for _ in holders {
            gate.signal()
        }
        for holder in holders {
            await holder.value
        }
    }

    /// Holds nothing yet.
    private init() {}
}
