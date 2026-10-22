internal import Foundation

/// DESIGN.md 5.5 `FeatureAudit` over one render's sidecar: no menu item title, control title, control accessibility
/// label or symbol belongs to the exclusion list of DESIGN.md 1.4 (Messages features that neither the Matrix
/// specification nor Fabric's documents have, which Fabric never draws, stubs, disables or hints at; rubric G17), and,
/// when the surface's menu trace is given, every menu item maps to a trace row of DESIGN.md 1.5.
///
/// Only chrome is read: transcript text, previews and names are what people wrote, and a message that mentions
/// "spam" is no Spam folder.
package enum FeatureAudit {
    /// The findings of `sidecar` in `context`, checking menu traces as `traces` says.
    package static func findings(in sidecar: RenderSidecar, context: FeatureContext, traces: MenuTraceCheck) -> [DesignFinding] {
        var findings: [DesignFinding] = []
        for view in sidecar.views {
            let isControl = view.accessibility.map { Self.controlRoles.contains($0.role) } ?? false
            if isControl {
                for run in view.textRuns {
                    findings += matches(of: run.text, place: .text, context: context).map {
                        DesignFinding(audit: .feature, render: sidecar.render, view: view.id, problem: $0)
                    }
                }
                if let label = view.accessibility?.label {
                    findings += matches(of: label, place: .accessibilityLabel, context: context).map {
                        DesignFinding(audit: .feature, render: sidecar.render, view: view.id, problem: $0)
                    }
                }
            }
            for symbol in view.symbols {
                findings += symbolMatches(of: symbol.name, context: context).map {
                    DesignFinding(audit: .feature, render: sidecar.render, view: view.id, problem: $0)
                }
            }
        }
        for menu in sidecar.menus {
            for item in menu.allItems where !item.title.isEmpty {
                findings += matches(of: item.title, place: .menuItem, context: context).map {
                    DesignFinding(audit: .feature, render: sidecar.render, view: nil, problem: $0)
                }
                if let symbol = item.symbol {
                    findings += symbolMatches(of: symbol, context: context).map {
                        DesignFinding(audit: .feature, render: sidecar.render, view: nil, problem: $0)
                    }
                }
                if case .against(let table) = traces, table.trace(of: item.title) == nil {
                    findings.append(
                        DesignFinding(audit: .feature, render: sidecar.render, view: nil, problem: .menuItemWithoutTrace(menu: menu.title, title: item.title)))
                }
            }
        }
        return findings
    }

    /// The exclusion entries `text` matches, as problems found at `place`.
    package static func matches(of text: String, place: FeaturePlace, context: FeatureContext) -> [AuditProblem] {
        let normalized = normalize(text)
        return ExcludedFeature.list.compactMap { entry in
            guard case .phrase(let phrase, let match) = entry.form else {
                return nil
            }
            let hit =
                switch match {
                case .words: containsWords(normalize(phrase), in: normalized)
                case .whole: normalized == normalize(phrase)
                }
            return hit ? .excludedFeature(entry: entry.feature, found: text, place: place) : nil
        }
    }

    /// The exclusion entries the symbol `name` matches in `context`.
    package static func symbolMatches(of name: String, context: FeatureContext) -> [AuditProblem] {
        ExcludedFeature.list.compactMap { entry in
            guard case .symbol(let prefix, let allowedIn) = entry.form, name == prefix || name.hasPrefix(prefix + ".") else {
                return nil
            }
            if let allowedIn, allowedIn == context {
                return nil
            }
            return .excludedFeature(entry: entry.feature, found: name, place: .symbol)
        }
    }

    /// The accessibility roles of controls, whose titles and labels are chrome.
    static let controlRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXCheckBox", "AXMenuItem", "AXTab", "AXTabGroup", "AXToolbarButton",
        "AXDisclosureTriangle", "AXSegmentedControl", "AXLink",
    ]

    /// `text` in lower case with ellipses, trailing colons and surrounding spaces removed, so "Send Later…" and
    /// "send later" compare equal.
    static func normalize(_ text: String) -> String {
        var cleaned = text.lowercased().replacing("…", with: "").replacing("...", with: "")
        while let last = cleaned.last, last == ":" || last == " " {
            cleaned.removeLast()
        }
        while let first = cleaned.first, first == " " {
            cleaned.removeFirst()
        }
        return cleaned
    }

    /// Whether `phrase` occurs in `text` with no letter or digit directly before or after it.
    static func containsWords(_ phrase: String, in text: String) -> Bool {
        guard !phrase.isEmpty else {
            return false
        }
        var searchStart = text.startIndex
        while let found = text.range(of: phrase, range: searchStart..<text.endIndex) {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if !(before.map(isWordCharacter) ?? false), !(after.map(isWordCharacter) ?? false) {
                return true
            }
            searchStart = text.index(after: found.lowerBound)
        }
        return false
    }

    /// Whether `character` belongs to a word.
    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

/// The kind of surface a render shows, where an excluded symbol may be allowed (the microphone belongs to calls).
package enum FeatureContext: Sendable, Equatable {
    /// A call window ([S25]).
    case calls
    /// Any other surface.
    case other
}

/// Whether the feature audit checks that each menu item traces to DESIGN.md 1.5.
package enum MenuTraceCheck: Sendable, Equatable {
    /// Menu items are checked only against the exclusion list.
    case notChecked
    /// Every menu item must map to a trace row of this table (W14.3's menu test supplies the menu bar's).
    case against(MenuTraceTable)
}

/// Menu item titles mapped to the DESIGN.md 1.5 feature they offer.
package struct MenuTraceTable: Sendable, Equatable {
    /// Title to feature row.
    package let rows: [String: String]

    /// A table of `rows`.
    package init(rows: [String: String]) {
        self.rows = rows
    }

    /// The trace row of `title`, compared without ellipsis, or `nil`.
    package func trace(of title: String) -> String? {
        let key = FeatureAudit.normalize(title)
        return rows.first { FeatureAudit.normalize($0.key) == key }?.value
    }
}

/// One entry of DESIGN.md 1.4's exclusion list as the audit matches it.
package struct ExcludedFeature: Sendable, Equatable {
    /// The 1.4 row it comes from.
    package let feature: String
    /// What a render must not hold.
    package let form: ExcludedForm

    /// An entry from its parts.
    package init(feature: String, form: ExcludedForm) {
        self.feature = feature
        self.form = form
    }

    /// The exclusion list of DESIGN.md 1.4 (and the strings and symbols 5.5 names), as titles and symbols.
    package static let list: [ExcludedFeature] = [
        phrase("Send Later", "Send Later"), phrase("Send Later", "Schedule Message"),
        phrase("Message effects and Text Effects", "Text Effects"), phrase("Message effects and Text Effects", "Message Effects"),
        phrase("Message effects and Text Effects", "Send with Effect"),
        phrase("Conversation backgrounds", "Backgrounds"), phrase("Conversation backgrounds", "Change Background"),
        phrase("Apple sticker packs and Attach Sticker", "Attach Sticker"), phrase("Genmoji", "Genmoji"),
        phrase("Image Playground", "Image Playground"), phrase("Ask Siri", "Ask Siri"), phrase("Translate", "Translate"),
        phrase("Translate", "Automatically Translate"), phrase("Search With Google", "Search With Google"), phrase("Spam", "Spam"),
        phrase("Spam", "Report Junk"), phrase("Recently Deleted", "Recently Deleted"), phrase("Unknown Senders", "Unknown Senders"),
        phrase("Unknown Senders", "Manage Filtering"), phrase("Unknown Senders", "Filter Unknown Senders"),
        phrase("Delete on this Mac only", "Delete on This Mac"), phrase("Share My Location", "Share My Location"),
        phrase("Request Location", "Request Location"), phrase("Find My", "Find My"), phrase("Contact Key Verification", "Contact Key Verification"),
        phrase("Create New Contact", "Create New Contact"), phrase("Add to Existing Contact", "Add to Existing Contact"),
        phrase("Share Focus Status", "Share Focus Status"), phrase("Shared with You", "Shared with You"),
        phrase("Download Attachments in iCloud", "Download Attachments in iCloud"), phrase("The Links tab", "Links", match: .whole),
        phrase("Name and Photo Sharing", "Name and Photo Sharing"), phrase("iMessage account settings", "iMessage"),
        phrase("Recording voice messages", "Record Audio"), phrase("Recording voice messages", "Audio Message"),
        phrase("Recording voice messages", "Voice Message"), phrase("Data detectors on times and dates", "Create Event"),
        ExcludedFeature(feature: "Recording voice messages", form: .symbol(prefix: "waveform", allowedIn: nil)),
        ExcludedFeature(feature: "Recording voice messages", form: .symbol(prefix: "mic", allowedIn: .calls)),
        ExcludedFeature(feature: "Recording voice messages", form: .symbol(prefix: "microphone", allowedIn: .calls)),
        ExcludedFeature(feature: "Image Playground", form: .symbol(prefix: "apple.image.playground", allowedIn: nil)),
    ]

    /// A phrase entry.
    private static func phrase(_ feature: String, _ text: String, match: PhraseMatch = .words) -> ExcludedFeature {
        ExcludedFeature(feature: feature, form: .phrase(text, match: match))
    }
}

/// What an exclusion entry matches.
package enum ExcludedForm: Sendable, Equatable {
    /// A title or label holding this phrase.
    case phrase(String, match: PhraseMatch)
    /// A symbol with this name or a name under it (`mic` matches `mic.fill`), allowed only in the given context.
    case symbol(prefix: String, allowedIn: FeatureContext?)
}

/// How a phrase entry matches a title.
package enum PhraseMatch: Sendable, Equatable {
    /// The phrase anywhere in the title as whole words.
    case words
    /// The whole title, for words common elsewhere ("Links").
    case whole
}
