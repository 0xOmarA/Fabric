/// DESIGN.md 5.5 `SymbolAudit` over one render's sidecar (revision 3): every SF Symbol a view or menu item draws is in
/// DESIGN.md 2.8's table (its four custom symbols included) and exists on this Mac. A symbol outside the table is an
/// icon nobody chose for its job, and a missing one draws nothing where the spec puts a glyph. Its
/// `encryptionNeverUsesThePadlock` rule (2.8, 3.14.1) keeps the padlock for join rules and the shields for
/// encryption and trust.
package enum SymbolAudit {
    /// The findings of `sidecar`, in view order, menu items last.
    package static func findings(in sidecar: RenderSidecar, table: Set<String> = sectionTwoEight) -> [DesignFinding] {
        var findings: [DesignFinding] = []
        for view in sidecar.views where view.visibility == .shown {
            for symbol in view.symbols {
                if !table.contains(symbol.name) {
                    findings.append(DesignFinding(audit: .symbol, render: sidecar.render, view: view.id, problem: .symbolNotInTable(name: symbol.name)))
                }
                if symbol.exists == .missing {
                    findings.append(DesignFinding(audit: .symbol, render: sidecar.render, view: view.id, problem: .symbolMissing(name: symbol.name)))
                }
            }
        }
        for menu in sidecar.menus {
            for item in menu.allItems {
                if let symbol = item.symbol, !table.contains(symbol) {
                    findings.append(DesignFinding(audit: .symbol, render: sidecar.render, view: nil, problem: .symbolNotInTable(name: symbol)))
                }
            }
        }
        return findings
    }

    /// Every symbol name of DESIGN.md 2.8's table, with the names this SDK reports for renamed ones (`mic.fill` is
    /// `microphone.fill` on macOS 27), so a correct symbol is never flagged because the system renamed it.
    package static let sectionTwoEight: Set<String> = documented.union(sdkNames.values)

    /// The symbol names DESIGN.md 2.8's Symbol column lists, spelled as the table spells them. Kept equal to the table
    /// by `symbolTableMatchesDesignSectionTwoEight`, so the audit and the design cannot disagree on a symbol.
    package static let documented: Set<String> = [
        "accessibility", "archivebox", "arrow.down.right.and.arrow.up.left.rectangle", "arrow.up.forward.square", "point.3.connected.trianglepath.dotted",
        "arrow.up.left.and.arrow.down.right.rectangle", "arrow.up.left.and.arrow.down.right", "arrow.down.right.and.arrow.up.left", "minus.magnifyingglass", "plus.magnifyingglass", "square", "chevron.up", "display", "headphones", "paperplane", "arrow.clockwise", "arrow.left", "arrow.right",
        "arrow.down", "arrow.down.to.line", "questionmark.circle",
        "arrow.triangle.2.circlepath", "arrow.up", "arrow.up.circle", "arrow.up.forward.app", "arrow.uturn.backward",
        "arrowshape.turn.up.left", "arrowshape.turn.up.right", "at", "at.circle", "at.circle.fill", "bell", "bell.and.waves.left.and.right", "bell.badge", "bell.fill", "bell.slash",
        "bell.slash.fill", "bold", "bubble.left", "bubble.left.and.bubble.right",
        "bubble.left.and.text.bubble.right", "bubble.left.and.text.bubble.right.fill", "calendar", "car",
        "chart.bar.xaxis", "checkmark", "checkmark.circle.fill", "checkmark.seal.fill", "checkmark.shield",
        "chevron.down", "chevron.left", "chevron.left.forwardslash.chevron.right", "chevron.right", "circle", "clock",
        "clock.arrow.circlepath", "curlybraces.square", "desktopcomputer", "doc", "doc.fill", "doc.on.doc",
        "doc.text.fill", "doc.zipper", "ellipsis", "ellipsis.circle", "envelope", "exclamationmark.bubble",
        "exclamationmark.circle", "exclamationmark.circle.fill", "exclamationmark.shield", "exclamationmark.triangle",
        "exclamationmark.triangle.fill", "externaldrive.badge.exclamationmark", "eye", "fabric.face.smiling",
        "fabric.face.smiling.badge.plus", "fabric.shield.dotted", "fabric.slash.square", "film.fill", "flag",
        "fork.knife", "gearshape", "globe", "hand.raised", "heart", "heart.square",
        "info.circle", "info.circle.fill", "internaldrive", "iphone", "italic", "key.fill", "keyboard", "laptopcomputer",
        "laptopcomputer.and.iphone", "leaf", "lightbulb", "line.3.horizontal.decrease",
        "line.3.horizontal.decrease.circle.fill", "link", "list.bullet", "list.number", "location", "location.fill",
        "lock", "lock.fill", "magnifyingglass", "megaphone", "message", "message.badge", "message.badge.filled.fill",
        "message.fill", "mic.fill", "mic.slash.fill", "music.note", "nosign", "number", "paintbrush", "paperplane.fill", "pencil",
        "person.2", "person.badge.minus", "person.badge.plus", "person.badge.shield.checkmark",
        "person.crop.circle.badge.exclamationmark", "person.crop.circle.badge.plus", "person.fill", "phone",
        "phone.arrow.down.left", "phone.down.fill", "photo.fill", "photo.on.rectangle",
        "pin", "pin.fill", "pin.slash", "play.fill", "plus", "plus.circle", "qrcode", "qrcode.viewfinder",
        "rectangle.on.rectangle", "rectangle.portrait.and.arrow.right", "server.rack", "shield.slash",
        "sportscourt", "square.3.layers.3d", "square.and.arrow.down", "square.and.arrow.up", "square.and.pencil", "square.grid.2x2", "star",
        "star.fill", "star.slash", "stop.fill", "strikethrough", "tag", "text.bubble", "text.quote",
        "textformat", "trash", "underline", "video", "video.fill", "video.slash.fill", "wifi.slash", "xmark",
        "xmark.circle.fill", "xmark.shield",
    ]

    /// The table's names this SDK reports under another name, keyed by the table's spelling: a view drawn with the
    /// table's name carries the system's name in its image, and the audit accepts either.
    package static let sdkNames: [String: String] = [
        "mic.fill": "microphone.fill", "mic.slash.fill": "microphone.slash.fill",
    ]

    /// `encryptionNeverUsesThePadlock` (DESIGN.md 2.8, 3.14.1): `lock` stands only at join-rule positions and never
    /// beside an encryption string; a shield-family symbol stands only on encryption, verification and device-trust
    /// roles and never at a join-rule position; and the retired padlocks (`lock.fill`, `lock.open`, `lock.shield`,
    /// `lock.slash`, `lock.circle.dotted`) stand nowhere. A position is read from the text the symbol's view and its
    /// siblings draw: encryption words ("encrypt") mark an encryption position, join-rule words (Public, Private,
    /// Invite only, Ask to join) a join-rule one.
    package static func padlockFindings(in sidecar: RenderSidecar) -> [DesignFinding] {
        var findings: [DesignFinding] = []
        let shown = sidecar.views.filter { $0.visibility == .shown }
        for view in shown {
            for symbol in view.symbols {
                let beside = shown.filter { $0.id == view.id || ($0.parent != nil && $0.parent == view.parent) }.flatMap(\.textRuns).map { $0.text.lowercased() }
                let encryption = beside.contains { $0.contains("encrypt") }
                let joinRule = beside.contains { text in joinRuleWords.contains { text.contains($0) } }
                let problem: AuditProblem? =
                    if retiredPadlocks.contains(symbol.name) {
                        .retiredPadlock(name: symbol.name)
                    } else if symbol.name == "lock", encryption {
                        .padlockOnEncryption(name: symbol.name)
                    } else if symbol.name.contains("shield"), joinRule {
                        .shieldOnJoinRule(name: symbol.name)
                    } else {
                        nil
                    }
                if let problem {
                    findings.append(DesignFinding(audit: .symbol, render: sidecar.render, view: view.id, problem: problem))
                }
            }
        }
        for item in sidecar.menus.flatMap(\.allItems) {
            if let symbol = item.symbol, retiredPadlocks.contains(symbol) {
                findings.append(DesignFinding(audit: .symbol, render: sidecar.render, view: nil, problem: .retiredPadlock(name: symbol)))
            }
        }
        return findings
    }

    /// The padlocks DESIGN.md 2.8 retires everywhere.
    package static let retiredPadlocks: Set<String> = ["lock.fill", "lock.open", "lock.shield", "lock.slash", "lock.circle.dotted"]

    /// Words that mark a join-rule position (3.7's header glyph, 3.15's room settings).
    static let joinRuleWords = ["public", "private", "invite only", "ask to join"]
}
