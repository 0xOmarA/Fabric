/// Registered render states grouped by surface.
package enum SetAStates {
    /// The keys, in the order the tables stand in section 3.
    package static let tables: [StateTableKeys] = [
        StateTableKeys(section: "3.3.5", states: [
            "no-account", "first-sync", "no-conversation-selected", "new-message", "store-cannot-open", "account-locked", "offline",
            "right-card-open", "narrow-window-below-1100-pt", "narrow-window-below-980-pt", "wide-window", "list-pane-collapsed",
            "inactive-window",
        ]),
        StateTableKeys(section: "3.4.4", states: [
            "read", "unread-with-alerts-on", "unread-with-alerts-hidden", "alerts-hidden-read", "invitation", "knocked", "selected",
            "selected-window-not-key", "hover", "typing", "not-delivered", "degraded", "leaving", "held", "keyboard-focus",
        ]),
        StateTableKeys(section: "3.4.9", states: [
            "loading", "empty-account", "empty-filter-or-scope", "offline", "degraded-room", "not-delivered", "unencrypted-unverified",
            "leave-from-this-mac-queued", "left-from-this-mac", "removed-or-banned", "left-from-another-device", "server-forgets-on-leave",
            "guest-account", "invite-or-preview-shown", "hide-alerts-loading", "large-public-room", "drag-in-progress",
        ]),
        StateTableKeys(section: "3.5.10", states: [
            "spaces-loading", "no-spaces", "200-spaces", "no-user-tags", "space-with-no-joined-conversations",
            "mentions-with-none-recorded", "mentions-loading", "tag-filter-with-no-match", "account-locked", "guest-account",
        ]),
        StateTableKeys(section: "3.6.6", states: [
            "loading", "no-results", "a-tab-with-no-results", "offline", "indexing", "error", "reduce-transparency-increase-contrast",
        ]),
        StateTableKeys(section: "3.7.4", states: [
            "no-conversation-selected", "room-encrypted", "room-not-encrypted", "one-to-one", "unnamed-group", "no-avatar",
            "preview-or-invite", "joining", "held", "name-or-topic-changes", "narrow-card", "inactive-window", "increase-contrast",
            "reduce-transparency",
        ]),
        StateTableKeys(section: "3.8.3", states: [
            "notcrosssigned", "identitylessdevice", "unauthenticatedsource", "deleteddevice", "otherusersdevice", "senderidentitychanged",
            "sentinclear-message", "sentinclear-ignorededit",
        ]),
        StateTableKeys(section: "3.8.5", states: [
            "loading-a-cold-room", "empty-conversation", "offline", "encrypted", "not-encrypted", "unverified-sender", "identity-changed",
            "verification-request", "not-delivered", "opening-a-linked-message-a-search-result-or-a", "linked-message-cannot-be-shown", "messages-beyond-the-window",
            "editing", "thread-open", "preview-held-conversation", "increase-contrast", "reduce-transparency", "inactive-window",
            "text-at-the-largest-steps",
        ]),
        StateTableKeys(section: "3.8.6", states: [
            "notfound", "forbidden", "unavailable", "storefailed",
        ]),
        StateTableKeys(section: "3.9", states: [
            "loading-a-thread", "empty-thread", "offline", "root-removed", "root-from-an-unverified-device",
            "upgraded-room-no-permission-to-send-held", "reduce-transparency-increase-contrast",
        ]),
        StateTableKeys(section: "3.11.6", states: [
            "new-message", "thread-reply", "rich-reply", "editing-a-message", "attachments", "formatting", "poll",
        ]),
        StateTableKeys(section: "3.11.10", states: [
            "encrypted", "not-encrypted", "draft-restored", "thread-card", "rich-reply", "editing-a-message", "formatting-row-on",
            "draft-attachments", "one-attachment-v1-10-or-later", "attachment-too-large", "draft-link-preview", "uploading", "poll-editor",
            "sticker-picker-open-encrypted", "results-with-pack-images-encrypted", "result-whose-shortcode-breaks-the-grammar",
            "finding-the-location", "location-not-allowed-or-no-fix", "slash-command-refused-by-the-room-s-rules-or",
            "submission-failed-before-leaving", "sending-paused-by-trust-policy", "no-permission-invite-preview-knock-states", "offline",
            "inactive-window",
        ]),
        StateTableKeys(section: "3.12.2", states: [
            "queued-sending", "waiting", "waiting-while-the-account-is-suspended", "held-it-waited-for-a-connection-for-an-hour-of",
            "waiting-behind-a-held-one-a-message-reaction", "a-held-room-act-an-invitation-a-removal-a-ban-a", "uploading", "sent",
            "a-redaction-of-this-message-on-its-way-undo-send", "blocked-contenttoolarge-filetoolarge", "blocked-trustpolicy",
            "failed-rejected-code", "failed-rejected-m-user-limit-exceeded-v1-18", "failed-rejected-m-resource-limit-exceeded-index",
            "failed-noanswer-the-room-send-retry-profile-gave", "failed-encryptionunsupported", "failed-notjoined-targetgone",
            "failed-attachmentunreadable-localfault",
        ]),
        StateTableKeys(section: "3.13.18", states: [
            "loading", "partial-members", "offline", "error", "person-s-server-not-responding", "pages", "increase-contrast",
            "reduce-transparency", "inactive-window",
        ]),
        StateTableKeys(section: "3.14.2", states: [
            "encrypted-conversation", "conversation-without-end-to-end-encryption", "verified-person", "pinned-or-unverified-person",
            "identity-changed", "message-authenticity-warning", "message-from-a-device-its-owner-has-not-cross",
            "verified-crosssignedunverifieduser-messages", "history-shared-on-invite", "history-visible-to-new-members-in-an-encrypted",
            "this-mac-unverified", "this-mac-verified-without-the-key-backup-s-key", "an-open-request-from-another-of-the-user-s-own", "a-notified-bridged-message", "own-identity-changed",
        ]),
        StateTableKeys(section: "3.14.9", states: [
            "incomingrequest", "waitingforpeer", "choosingmethod", "choosingmethod-with-no-row", "negotiating", "comparing-emoji",
            "comparing-numbers", "qr-shown", "qr-scan", "peerscanned", "waitingforpeertoconfirm", "finishing", "finished-verified",
            "finished-verifiedwithoutsecrets-own-devices", "finished-every-other-result",
        ]),
        StateTableKeys(section: "3.15.5", states: [
            "own-membership-join", "own-membership-invite", "own-membership-knock", "own-membership-ban",
            "own-membership-leave-that-ended-a-knock", "the-room-s-version-when-known-is-not-among-m",
            "a-guest-account-a-row-below-that-gives-join-and", "a-guest-account-and-a-room-where-a-member-would",
            "join-rule-public-or-no-join-rule-known", "restricted-in-a-version-with-restricted-joins-on-1",
            "restricted-in-a-version-with-restricted-joins-on-2", "knock-in-a-version-with-knocking-on-a-server",
            "knock-restricted-in-a-version-with-knock-1", "knock-restricted-in-a-version-with-knock-2",
            "a-knock-restricted-or-knock-restricted-rule", "join-rule-invite-or-private-a-rule-fabric-does",
        ]),
        StateTableKeys(section: "3.15.7", states: [
            "invitation-from-a-known-person", "invitation-from-a-stranger", "invitation-posing-as-a-known-person",
        ]),
        StateTableKeys(section: "3.24", states: [
            "loading-values", "no-account-signed-in", "background-delivery-needs-approval", "notification-permission-denied",
            "agent-access-off", "no-apps-yet", "a-pending-agent-request", "this-mac-unverified", "recovery-key-not-saved", "server-facts-not-read-yet", "offline",
            "account-restricted",
            "name-or-status-edited-not-saved", "removing-the-display-name",
        ]),
        StateTableKeys(section: "3.25.1", states: [
            "none-ringing-connecting-live-or-held", "a-call-in-this-conversation-rings-for-the-user-1",
            "a-call-in-this-conversation-rings-for-the-user-2", "a-call-in-this-conversation-rings-for-the-peer",
            "a-call-of-the-account-in-another-conversation-in",
        ]),
        StateTableKeys(section: "3.25.4", states: [
            "calling", "connecting", "connected", "reconnecting", "held-here", "held-by-the-peer", "ended-here", "declined-here",
            "declined-by-the-peer", "no-answer", "missed", "answered-elsewhere", "connection-failed", "ended-by-the-peer",
            "peer-media-failed", "media-failed-here", "server-not-reached", "server-refused", "slept-through", "identity-changed",
        ]),
        StateTableKeys(section: "3.30.5", states: [
            "journalentered", "journalenteredunconfirmed", "sessionendedelsewhere", "refused-sessionalreadyended", "journalnotentered",
            "stayed-ended-failed", "stayed-ended-parked-accountrestricted", "stayed-any-other-reason", "stayed-interrupted-mayhaveleft",
            "stayed-notowned", "stayed-storeunreadable", "refused-consentforanothersubject", "stayed-stayed",
            "stayed-interrupted-held-queued-the-run-ended", "stayed-interrupted-held-awaitinguser-the-run",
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
