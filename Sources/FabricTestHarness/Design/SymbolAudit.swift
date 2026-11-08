/// DESIGN.md 5.5 `SymbolAudit` over one render's sidecar: every SF Symbol a view or menu item draws is in DESIGN.md
/// 2.8's table and exists on this Mac. A symbol outside the table is an icon nobody chose for its job, and a missing
/// one draws nothing where the spec puts a glyph.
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
        "square.and.pencil", "line.3.horizontal.decrease", "magnifyingglass", "sidebar.left", "video", "phone", "video.fill", "phone.fill",
        "chevron.right", "plus", "face.smiling", "photo.on.rectangle", "seal", "doc", "location.fill", "list.bullet",
        "bubble.left.and.bubble.right", "message.badge", "person.2", "tag", "chevron.up", "arrow.down", "at", "message.badge.filled.fill",
        "message.fill", "bell.slash.fill", "bell.fill", "bell.slash", "pin", "pin.slash", "pin.fill", "arrowshape.turn.up.left",
        "bubble.left.and.text.bubble.right", "square.and.arrow.up", "document.on.document", "trash", "xmark", "checkmark",
        "exclamationmark.circle.fill", "exclamationmark.triangle.fill", "checkmark.seal.fill", "lock.fill", "lock.open",
        "lock.circle.dotted", "lock.slash", "exclamationmark.shield", "heart.fill", "hand.thumbsup.fill", "hand.thumbsdown.fill",
        "exclamationmark.2", "questionmark", "square.grid.2x2.fill", "chevron.left", "square.and.arrow.down", "circle",
        "externaldrive.badge.exclamationmark", "wifi.slash", "laptopcomputer", "desktopcomputer", "iphone", "arrow.up.forward.app",
        "envelope", "gearshape", "bell.badge", "lock.shield", "internaldrive", "ellipsis.circle", "mic.fill", "mic.slash.fill",
        "video.slash.fill", "rectangle.on.rectangle", "ellipsis", "phone.down.fill", "qrcode", "qrcode.viewfinder", "key.fill",
        "arrow.clockwise", "person.badge.shield.checkmark",
    ]

    /// The table's names this SDK reports under another name, keyed by the table's spelling: a view drawn with the
    /// table's name carries the system's name in its image, and the audit accepts either.
    package static let sdkNames: [String: String] = [
        "mic.fill": "microphone.fill", "mic.slash.fill": "microphone.slash.fill",
    ]
}
