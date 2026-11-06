internal import Foundation


/// Set A of the render matrix (DESIGN.md 5.3): every row of every state table of section 3 as a render key's state,
/// table by table. A surface package renders these keys; `renderMatrixCoversEveryStateTable` reads section 3 of
/// DESIGN.md and fails when a row has no key here or a key here names no row, so a state added to the spec cannot
/// go unrendered and a key cannot outlive its row. A table is one whose first column is headed "State"; the pointer
/// tables (a "Specified in" column) list states specified elsewhere and are not tables of their own.
///
/// The day-label variants of 5.2 (`day-1`, `day-3`, `day-10`) are variants of the transcript's states, not rows.
package enum SetAStates {
    /// The keys, in the order the tables stand in section 3.
    package static let tables: [StateTableKeys] = [
        StateTableKeys(section: "3.3.5", states: [
            "no-account", "first-sync", "no-conversation-selected", "new-message", "store-cannot-open", "account-locked", "offline",
            "right-card-open", "narrow-window-below-1100-pt", "narrow-window-below-980-pt", "wide-window", "list-pane-collapsed",
            "list-pane-icon-only", "inactive-window",
        ]),
        StateTableKeys(section: "3.4.4", states: [
            "read", "unread-with-alerts-on", "unread-with-alerts-hidden", "alerts-hidden-read", "invitation", "knocked", "selected",
            "selected-window-not-key", "hover", "typing", "not-delivered", "degraded", "leaving", "held", "new-message", "keyboard-focus",
        ]),
        StateTableKeys(section: "3.4.9", states: [
            "loading", "empty-account", "empty-filter-or-scope", "offline", "degraded-room", "not-delivered", "unencrypted-unverified",
            "leave-from-this-mac-queued", "left-from-this-mac", "removed-or-banned", "left-from-another-device", "server-forgets-on-leave",
            "guest-account", "invite-or-preview-shown", "hide-alerts-loading", "large-public-room", "drag-in-progress",
        ]),
        StateTableKeys(section: "3.5.10", states: [
            "spaces-loading", "no-spaces", "200-spaces", "no-user-tags", "space-with-no-joined-conversations", "mentions-with-none-recorded",
            "mentions-loading", "tag-filter-with-no-match", "account-locked", "guest-account",
        ]),
        StateTableKeys(section: "3.6.6", states: [
            "loading", "no-results", "a-tab-with-no-results", "offline", "indexing", "error", "reduce-transparency-increase-contrast",
        ]),
        StateTableKeys(section: "3.7.4", states: [
            "no-conversation-selected", "room-encrypted", "room-not-encrypted", "one-to-one", "unnamed-group", "no-avatar", "preview-or-invite",
            "joining", "held", "name-or-topic-changes", "narrow-card", "inactive-window", "increase-contrast", "reduce-transparency",
        ]),
        StateTableKeys(section: "3.8.5", states: [
            "loading-a-cold-room", "empty-conversation", "offline", "encrypted", "not-encrypted", "unverified-sender", "identity-changed",
            "verification-request", "not-delivered", "opening-a-linked-message-a-search-result-or-a", "linked-message-cannot-be-shown", "editing",
            "thread-open", "preview-held-conversation", "increase-contrast", "reduce-transparency", "inactive-window", "text-at-the-largest-steps",
        ]),
        StateTableKeys(section: "3.9", states: [
            "loading-a-thread", "empty-thread", "offline", "root-removed", "root-from-an-unverified-device",
            "upgraded-room-no-permission-to-send-held", "reduce-transparency-increase-contrast",
        ]),
        StateTableKeys(section: "3.11.10", states: [
            "encrypted", "not-encrypted", "draft-restored", "thread-card", "rich-reply", "editing-a-message", "formatting-row-on",
            "draft-attachments", "one-attachment-v1-10-or-later", "attachment-too-large", "draft-link-preview", "uploading", "poll-editor",
            "sticker-picker-open-encrypted", "results-with-pack-images-encrypted", "result-whose-shortcode-breaks-the-grammar",
            "finding-the-location", "location-not-allowed-or-no-fix", "slash-command-refused-by-the-room-s-rules-or",
            "submission-failed-before-leaving", "sending-paused-by-trust-policy", "no-permission-invite-preview-knock-states", "offline",
            "inactive-window",
        ]),
        StateTableKeys(section: "3.13.18", states: [
            "loading", "partial-members", "offline", "error", "person-s-server-not-responding", "pages", "increase-contrast", "reduce-transparency",
            "inactive-window",
        ]),
        StateTableKeys(section: "3.14.2", states: [
            "encrypted-conversation", "conversation-without-end-to-end-encryption", "verified-person", "pinned-or-unverified-person",
            "identity-changed", "message-authenticity-warning", "message-from-a-device-its-owner-has-not-cross",
            "verified-crosssignedunverifieduser-messages", "history-shared-on-invite", "history-visible-to-new-members-in-an-encrypted",
            "this-mac-unverified", "an-open-request-from-another-of-the-user-s-own", "a-notified-bridged-message", "own-identity-changed",
        ]),
        StateTableKeys(section: "3.24", states: [
            "loading-values", "no-account-signed-in", "background-delivery-needs-approval", "notification-permission-denied", "agent-access-off",
            "no-apps-yet", "a-pending-agent-request", "this-mac-unverified", "server-facts-not-read-yet", "offline", "account-restricted",
        ]),
    ]

    /// The render keys of set A for `table` in `appearance` at the standard window. A state named alike in another
    /// table of the same surface (3.4.4's row and 3.4.9's list both have "Not delivered") takes its section's last
    /// number in front (`4-not-delivered`, `9-not-delivered`), so no two rows share a render file.
    package static func keys(of table: StateTableKeys, appearance: DesignAppearance) throws(RenderKeyError) -> [RenderKey] {
        let others = Set(tables.filter { $0.surface == table.surface && $0.section != table.section }.flatMap(\.states))
        let tail = table.section.split(separator: ".").last.map(String.init) ?? table.section
        var keys: [RenderKey] = []
        for state in table.states {
            keys.append(try RenderKey(surface: table.surface, state: others.contains(state) ? "\(tail)-\(state)" : state, appearance: appearance))
        }
        return keys
    }
}

/// One state table's render states.
package struct StateTableKeys: Sendable, Equatable {
    /// The section of DESIGN.md that holds the table (`3.4.9`).
    package let section: String
    /// The state names, one per row, in row order.
    package let states: [String]

    /// A table's keys.
    package init(section: String, states: [String]) {
        self.section = section
        self.states = states
    }

    /// The surface the table belongs to: section 3.N is MAP's surface N (`s4` for 3.4.9).
    package var surface: String {
        "s" + (section.split(separator: ".").dropFirst().first.map(String.init) ?? section)
    }
}

/// Reads the state tables of DESIGN.md's section 3.
package enum StateTableReader {
    /// Each state table of section 3 of `design` (the text of DESIGN.md), with its rows' state names.
    package static func tables(inDesign design: String) -> [StateTableKeys] {
        let lines = design.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let start = lines.firstIndex(where: { $0.hasPrefix("## 3. Surfaces") }) else {
            return []
        }
        let end = lines[start...].firstIndex { $0.hasPrefix("## 4.") } ?? lines.endIndex
        var tables: [StateTableKeys] = []
        var section = ""
        var index = start
        while index < end {
            let line = lines[index]
            if let number = sectionNumber(of: line) {
                section = number
            }
            guard isStateTableHeader(line) else {
                index += 1
                continue
            }
            var cells: [String] = []
            var row = index + 2
            while row < end, lines[row].hasPrefix("|") {
                cells.append(firstCell(of: lines[row]))
                row += 1
            }
            tables.append(StateTableKeys(section: section, states: names(of: cells)))
            index = row
        }
        return tables
    }

    /// The state names of a table's first cells: each cell's words without parentheses, brackets and backticks, in
    /// lower case joined by hyphens, at most 48 characters; rows whose names would collide keep their parentheses.
    package static func names(of cells: [String]) -> [String] {
        let short = cells.map { name(of: $0, keepingParentheses: false) }
        return zip(cells, short).map { cell, name in
            short.filter { $0 == name }.count > 1 ? self.name(of: cell, keepingParentheses: true) : name
        }
    }

    /// One cell's state name.
    package static func name(of cell: String, keepingParentheses: Bool) -> String {
        var text = keepingParentheses ? cell : removing(from: cell, open: "(", close: ")")
        text = removing(from: text, open: "[", close: "]").lowercased()
        let words = text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        var kept: [String] = []
        for word in words {
            if !kept.isEmpty, (kept + [word]).joined(separator: "-").count > 48 {
                break
            }
            kept.append(word)
        }
        return kept.joined(separator: "-")
    }

    /// `text` without every span from `open` to the next `close`.
    private static func removing(from text: String, open: Character, close: Character) -> String {
        var kept = ""
        var depth = 0
        for character in text {
            if character == open {
                depth += 1
            } else if character == close, depth > 0 {
                depth -= 1
            } else if depth == 0 {
                kept.append(character)
            }
        }
        return kept
    }

    /// The section number a heading of section 3 names (`3.4.9`), or `nil`.
    private static func sectionNumber(of line: String) -> String? {
        guard line.hasPrefix("###") else {
            return nil
        }
        let words = line.drop { $0 == "#" }.split(separator: " ")
        guard let number = words.first, number.hasPrefix("3."), number.allSatisfy({ $0.isNumber || $0 == "." }) else {
            return nil
        }
        return String(number)
    }

    /// Whether `line` heads a state table: its first column is "State" and no column is "Specified in".
    private static func isStateTableHeader(_ line: String) -> Bool {
        line.hasPrefix("|") && firstCell(of: line) == "State" && !line.contains("Specified in")
    }

    /// A table row's first cell, trimmed.
    private static func firstCell(of line: String) -> String {
        let cells = line.split(separator: "|", omittingEmptySubsequences: false)
        return cells.count > 1 ? cells[1].trimmingCharacters(in: .whitespaces) : ""
    }
}
