package import FabricCore
package import FabricPresentation
internal import FabricSync

/// Edits in place with typed changes, kept while their conversation or thread is not shown (DESIGN.md C61), so leaving a
/// room or a thread never throws away what was typed into an edit: the edit comes back, beside the composer that
/// conversation or thread has then, once its message's row shows again in the same account's timeline. An edit whose
/// message went away meanwhile (removed, or a removal on its way), or whose save was recorded while it was away, is
/// dropped when its place shows again; an untouched edit is never kept. The edits of an account that leaves go with it
/// (`drop(account:)`), so none keeps its session alive and none comes back to a later sign-in.
///
/// ```swift
/// if editor.hasChanges { parked.park(editor) } else { editor.close() }
/// if let editor = parked.take(at: timeline.key, for: composer, in: timeline.displayed) { show(editor) }
/// ```
@MainActor
package final class ParkedInlineEdits {
    /// The kept edits, one per timeline (account, room, and main timeline or thread).
    private var edits: [TimelineKey: InlineEditor] = [:]

    /// No edit kept.
    package init() {}

    /// Keeps `editor`, its suggestions panel closed, until its timeline shows again; it replaces an edit kept there before.
    package func park(_ editor: InlineEditor) {
        editor.close()
        edits[editor.timeline] = editor
    }

    /// The edit kept for `timeline` once its message's row is among `displayed`, given to `composer`, the composer
    /// `timeline` shows now; `nil` while there is none or its row is not shown yet. A kept edit whose message went away,
    /// or which no longer edits (its save was recorded while it was away), is dropped.
    package func take(at timeline: TimelineKey, for composer: ComposerController, in displayed: [TimelineItem]) -> InlineEditor? {
        guard let editor = edits[timeline], let item = displayed.first(where: { $0.id == .item(.event(editor.message.event)) }) else {
            return nil
        }
        edits[timeline] = nil
        guard editor.isEditing, case .message(let message) = item.content, message.header.authorship == .own, message.header.pendingRedaction == .none else {
            return nil
        }
        editor.reattach(to: composer)
        return editor
    }

    /// Forgets the edit kept for `timeline`: its room's composer gave way to a bar.
    package func drop(at timeline: TimelineKey) {
        edits[timeline] = nil
    }

    /// Forgets every edit kept for `account`, which left (signed out or removed, DESIGN.md 3.19).
    package func drop(account: AccountKey) {
        edits = edits.filter { $0.key.account != account }
    }

    /// Whether an edit is kept for `timeline`.
    package func holds(at timeline: TimelineKey) -> Bool {
        edits[timeline] != nil
    }
}
