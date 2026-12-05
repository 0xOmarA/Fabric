import AppKit
import FabricTestHarness
import FabricUI
import Foundation

/// What the list pane draws, read from a render's sidecar (DESIGN.md 3.4.3, 3.4.8, 3.20.2): the section headers'
/// icons, carets, names and fonts, which must be one treatment in light and dark (`SidebarLook.sectionHeaderProblems`), and
/// the footer lines [C36] at the pane's foot, each with its glyph and its whole sentence, never cut, never a bare
/// status line beside them and never over the list's rows (`footerCoverProblems`). The text checks read the sidecar's
/// text runs, never the pixels.
@MainActor
enum SidebarLook {
    /// The class names the checks look for.
    static let headerClass = "FabricUI.SidebarSectionHeaderView"
    static let caretClass = "FabricComponents.SectionCaretView"
    static let iconClass = "FabricUI.SectionIconView"
    static let footerRowClass = "FabricUI.HealthLineRowView"
    static let listPaneClass = "FabricComponents.ListPaneView"
    static let tableClass = "FabricUI.RoomListTableView"

    /// One section header as drawn: whether its caret and its icon show and where, and its name's text, font, size and
    /// start.
    struct Header: Equatable, CustomStringConvertible {
        let caretShown: Bool
        let caret: DesignRect?
        let iconShown: Bool
        let icon: DesignRect?
        let name: String
        let font: String
        let size: Double
        let nameX: Double

        var description: String {
            "\(name): caret \(caretShown ? "shown" : "not shown") at \(caret.map { "\($0.x)" } ?? "none"), icon \(iconShown ? "shown" : "not shown"), "
                + "\(font) \(size) at x \(nameX)"
        }
    }

    /// The section headers the list pane draws, top to bottom: those shown inside the scrolling list's visible area.
    ///
    /// The table keeps row views for rows outside its visible rows, not hidden and never drawn: the rows AppKit
    /// prepared around them and, after the window shrinks, those of the taller list until AppKit next prepares its
    /// content, at a moment of its own that the scene's rest does not see. A render at 760 x 480 straight after one at
    /// 1440 x 900 held a "Low priority" header 446 pt below the list's foot in 12 of 20 runs and none in the others;
    /// counting it compared AppKit's cache, not what either render draws.
    static func headers(in sidecar: RenderSidecar) -> [Header] {
        let views = sidecar.views
        guard let scroll = listScroll(in: sidecar) else {
            return []
        }
        return views.filter { $0.className == headerClass && $0.visibility == .shown && !$0.frame.intersection(scroll.frame).isEmpty }.sorted { $0.frame.y < $1.frame.y }.map { header in
            let children = views.filter { $0.parent == header.id }
            let caret = children.first { $0.className == caretClass }
            let icon = children.first { $0.className == iconClass }
            let run = children.lazy.flatMap(\.textRuns).first
            return Header(
                caretShown: caret?.visibility == .shown && (caret?.alpha ?? 0) > 0, caret: caret?.frame,
                iconShown: icon?.visibility == .shown && (icon?.alpha ?? 0) > 0 && (icon?.frame.width ?? 0) > 0, icon: icon?.frame,
                name: run?.text ?? "", font: run?.font ?? "", size: run?.size ?? 0, nameX: run?.frame.x ?? -1)
        }
    }

    /// `SidebarLook.sectionHeaderProblems` (3.4.3, C33): the light and the dark render of one state draw the same
    /// headers in one treatment: every header shows its icon or, without one, its caret, and its caret, its icon, its
    /// name's font, size and start are the same in both. A light form that hides both at rest, moves the name or draws
    /// it Bold fails.
    static func sectionHeaderProblems(light: RenderSidecar, dark: RenderSidecar) -> [String] {
        let lit = headers(in: light), darkHeaders = headers(in: dark)
        var problems: [String] = []
        if lit.isEmpty {
            problems.append("no section header drawn in \(light.render)")
        }
        if lit.map(\.name) != darkHeaders.map(\.name) {
            problems.append("light draws \(lit.map(\.name)), dark \(darkHeaders.map(\.name))")
        }
        for header in lit + darkHeaders where header.caretShown == header.iconShown {
            problems.append("not one of icon and caret shown: \(header)")
        }
        for (light, dark) in zip(lit, darkHeaders)
        where light.caret != dark.caret || light.icon != dark.icon || light.iconShown != dark.iconShown || light.font != dark.font || light.size != dark.size
            || light.nameX != dark.nameX
        {
            problems.append("light \(light) differs from dark \(dark)")
        }
        return problems
    }

    /// One footer line as drawn: its sentence (the row's label), the symbol of its glyph (nil for the spinner) and
    /// whether the sentence is cut.
    struct FooterLine: Equatable, CustomStringConvertible {
        let text: String
        let symbol: String?
        let spinner: Bool
        let cut: Bool
        let frame: DesignRect

        var description: String {
            "\"\(text)\" (\(symbol ?? (spinner ? "spinner" : "no glyph"))\(cut ? ", cut" : ""))"
        }
    }

    /// The footer lines shown at the list pane's foot, top to bottom.
    static func footerLines(in sidecar: RenderSidecar) -> [FooterLine] {
        let views = sidecar.views
        return views.filter { $0.className == footerRowClass && $0.visibility == .shown && $0.frame.height > 0 }.sorted { $0.frame.y < $1.frame.y }.map { row in
            let children = views.filter { $0.parent == row.id }
            let run = children.lazy.flatMap(\.textRuns).first { !$0.text.isEmpty }
            let symbol = children.lazy.flatMap(\.symbols).first?.name
            let spinner = children.contains { $0.className.hasSuffix("WaitingSpinner") }
            return FooterLine(
                text: run?.text ?? row.accessibility?.label ?? "", symbol: symbol, spinner: spinner, cut: run.map(isCut) ?? false, frame: row.frame)
        }
    }

    /// Whether `run`'s text needs more lines than its frame holds at its width (the label's cell keeps 2 pt on each
    /// side), so the field draws it cut with an ellipsis.
    static func isCut(_ run: SidecarTextRun) -> Bool {
        guard let font = NSFont(name: run.font, size: run.size) else {
            return true
        }
        let needed = NSAttributedString(string: run.text, attributes: [.font: font]).boundingRect(
            with: CGSize(width: max(run.frame.width - 4, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return needed.height.rounded(.up) > run.frame.height + 1
    }

    /// The text runs drawn inside the list pane outside its list header, its scrolling list (rows and section headers),
    /// the "Unread mentions" capsule and the footer lines: what a status line of the pane's own would draw.
    static func strayPaneText(in sidecar: RenderSidecar) -> [String] {
        let views = sidecar.views
        guard let pane = views.first(where: { $0.className == listPaneClass && $0.visibility == .shown }) else {
            return []
        }
        var parents: [Int: Int] = [:]
        for view in views {
            parents[view.id] = view.parent
        }
        let owners: Set<String> = [footerRowClass, "FabricUI.ListHeaderView", "FabricComponents.UnreadMentionsCapsuleHost"]
        let ownerIDs = Set(views.filter { owners.contains($0.className) || $0.className.hasSuffix("ListScrollView") }.map(\.id))
        func owned(_ id: Int) -> Bool {
            var current: Int? = id
            while let at = current {
                if ownerIDs.contains(at) {
                    return true
                }
                current = parents[at]
            }
            return false
        }
        let inside = { (frame: DesignRect) in
            frame.x >= pane.frame.x && frame.x + frame.width <= pane.frame.x + pane.frame.width + 0.5 && frame.y >= pane.frame.y
                && frame.y + frame.height <= pane.frame.y + pane.frame.height + 0.5
        }
        return views.filter { $0.visibility == .shown && !owned($0.id) }.flatMap(\.textRuns).filter { !$0.text.isEmpty && inside($0.frame) }.map(\.text)
    }

    /// The list pane's scrolling list: the pane's own `ListScrollView`, never another pane's list.
    static func listScroll(in sidecar: RenderSidecar) -> SidecarView? {
        let views = sidecar.views
        guard let pane = views.first(where: { $0.className == listPaneClass && $0.visibility == .shown }) else {
            return nil
        }
        return views.first { $0.parent == pane.id && $0.className.hasSuffix("ListScrollView") && $0.visibility == .shown }
    }

    /// The list's text drawn under the footer lines (C36, 3.4.8): each text run of the scrolling list (its rows and
    /// section headers), cut to the part the list shows, that overlaps a shown footer line's frame. The footer has no
    /// backdrop, so any such run prints the line's sentence over a room's name; the list ends at the top line instead.
    static func listTextUnderFooter(in sidecar: RenderSidecar) -> [String] {
        let views = sidecar.views
        guard let scroll = listScroll(in: sidecar) else {
            return []
        }
        var parents: [Int: Int] = [:]
        for view in views {
            parents[view.id] = view.parent
        }
        func inList(_ id: Int) -> Bool {
            var current = parents[id]
            while let at = current {
                if at == scroll.id {
                    return true
                }
                current = parents[at]
            }
            return false
        }
        let lines = footerLines(in: sidecar)
        let runs = views.filter { $0.visibility == .shown && inList($0.id) }.flatMap(\.textRuns).filter { !$0.text.isEmpty }
        return runs.flatMap { run -> [String] in
            let drawn = run.frame.intersection(scroll.frame)
            guard !drawn.isEmpty else {
                return []
            }
            return lines.filter { !drawn.intersection($0.frame).isEmpty }.map { "\"\(run.text)\" at \(drawn) under \($0) at \($0.frame)" }
        }
    }

    /// A list longer than the pane under footer lines (row 20's skeleton segments; C36, 3.4.8): the footer shows at
    /// least one line, the list's rows run on past what the pane shows, and no list text is drawn under a line
    /// (`listTextUnderFooter`). A list that ran on under the footer, with only an inset at its foot, fails.
    static func footerCoverProblems(in sidecar: RenderSidecar) -> [String] {
        var problems: [String] = []
        let lines = footerLines(in: sidecar)
        if lines.isEmpty {
            problems.append("the footer draws no line")
        }
        guard let scroll = listScroll(in: sidecar) else {
            return problems + ["the list pane draws no list"]
        }
        let views = sidecar.views
        let clip = views.first { $0.parent == scroll.id && $0.className.hasSuffix("ClipView") }
        if let table = clip.flatMap({ clip in views.first { $0.parent == clip.id && $0.className == tableClass } }) {
            if table.frame.height <= scroll.frame.height {
                problems.append("the list is \(table.frame.height) pt, no longer than the \(scroll.frame.height) pt it shows")
            }
        } else {
            problems.append("the list draws no table")
        }
        return problems + listTextUnderFooter(in: sidecar)
    }

    /// Row 17's transport failure at the pane's foot (3.20.2, C36, MAP §21; F18 of the W14.15 review): with the network
    /// path up it is `server` out of reach, one footer line, the outline `exclamationmark.triangle` with "Can't reach
    /// <server> · Fabric will keep trying" whole, never the no-path line "Offline · Fabric will reconnect", with no
    /// status line of the pane's own beside it and no list text under it. The card beside it is not checked.
    static func unreachableProblems(in sidecar: RenderSidecar, server: String) -> [String] {
        var problems: [String] = []
        let lines = footerLines(in: sidecar)
        let sentence = "Can't reach \(server) · Fabric will keep trying"
        let unreachable = lines.filter { $0.text == sentence }
        if unreachable.count != 1 {
            problems.append("the footer draws \(lines), not one line \"\(sentence)\"")
        }
        for line in unreachable where line.symbol != "exclamationmark.triangle" || line.cut {
            problems.append("the line is \(line), not exclamationmark.triangle with its whole sentence")
        }
        for line in lines where line.text == HealthLine.offline.text {
            problems.append("the footer draws the no-path line \(line) for a server out of reach")
        }
        let stray = strayPaneText(in: sidecar)
        if !stray.isEmpty {
            problems.append("the list pane draws \(stray) outside its rows and footer lines")
        }
        problems += listTextUnderFooter(in: sidecar)
        return problems
    }

    /// Row 19's catch-up at the pane's foot (3.20.2, C36; F19 of the W14.15 review): one waiting line with the spinner
    /// (the catch-up's progress, the one line that says the list is catching up), its sentence whole on as many lines
    /// as it needs, with no status line of the pane's own under it and no list text under it. The account's recovery
    /// reminder line may stand beside it, as A62 keeps optional reminders in the sidebar.
    static func catchUpProblems(in sidecar: RenderSidecar) -> [String] {
        var problems: [String] = []
        let lines = footerLines(in: sidecar).filter { $0.text != BannerCopy.recoverySidebar }
        if lines.count != 1 || lines.first?.spinner != true {
            problems.append("the footer draws \(lines), not one waiting line")
        }
        for line in lines where line.cut {
            problems.append("the line \(line) is cut at \(line.frame)")
        }
        let stray = strayPaneText(in: sidecar)
        if !stray.isEmpty {
            problems.append("the list pane draws \(stray) outside its rows and footer lines")
        }
        problems += listTextUnderFooter(in: sidecar)
        return problems
    }
}
