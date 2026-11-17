package import AppKit
package import FabricCore
package import FabricPresentation

/// The secrets the window puts on a pasteboard (a recovery key's Copy, on first run and in Settings): each is marked so
/// clipboard managers and other apps neither show it nor keep it in a history (nspasteboard.org's concealed and
/// transient marks), and taken off after `lifetime`, or when Fabric quits sooner, unless something else was copied
/// meanwhile. The clearing is the window's work, slept on its clock, so it outlives the pages it was copied from.
///
/// ```swift
/// window.secretCopies.copy(key, to: window.pane.pasteboard, tasks: window.tasks, time: window.parts.time)
/// ```
@MainActor
package final class SecretCopies {
    /// How long a copied secret stays on the pasteboard: long enough to paste it into a password manager, and then it
    /// goes, as password managers clear what they copy.
    package static let lifetime = Duration.seconds(90)
    /// The marks that tell clipboard managers and other apps that a copied value is a secret: not to be shown
    /// (concealed) and not to be kept in a history (transient).
    package static let marks = [NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"), NSPasteboard.PasteboardType("org.nspasteboard.TransientType")]

    /// The copies still to be taken off: the pasteboard and its change count right after the copy.
    private var pending: [(board: NSPasteboard, change: Int)] = []

    /// No copy yet.
    package init() {}

    /// Puts `secret` on `board`, marked, and takes it off after `lifetime` (slept on `time` in `tasks`) unless something
    /// else was copied meanwhile.
    package func copy(_ secret: String, to board: NSPasteboard, tasks: ModelTasks, time: TimeSource) {
        board.clearContents()
        board.declareTypes([.string] + Self.marks, owner: nil)
        board.setString(secret, forType: .string)
        for mark in Self.marks {
            board.setString("", forType: mark)
        }
        let change = board.changeCount
        pending.append((board, change))
        let clock = OpenedClock.continuous(of: time)
        tasks.spawn { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: Self.lifetime)
            } catch {
                return
            }
            self?.clear(board, at: change)
        }
    }

    /// Fabric quits: every copy still on its pasteboard is taken off now.
    package func clearAll() {
        let copies = pending
        pending = []
        for copy in copies where copy.board.changeCount == copy.change {
            copy.board.clearContents()
        }
    }

    /// Takes the copy made at `change` off `board` when nothing was copied since.
    private func clear(_ board: NSPasteboard, at change: Int) {
        pending.removeAll { $0.board === board && $0.change == change }
        if board.changeCount == change {
            board.clearContents()
        }
    }
}
