import AppKit
import FabricAccount
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import SwiftUI
import Testing

/// Navigation, account identity, selection, focus, and accessibility in the production Settings columns.
@MainActor
@Suite
struct SettingsPaneListLookTests {
    /// Ava's account.
    let ava: SettingsAccount
    /// Ben's account.
    let ben: SettingsAccount
    /// A second account named "Ava Chen", on another server.
    let otherAva: SettingsAccount

    /// The accounts.
    init() throws {
        ava = SettingsAccount(
            key: try AccountKey("0123456789abcdef0123456789abcdef"), userId: try UserId("@ava:example.org"), displayName: UserText("Ava Chen"), access: .member)
        ben = SettingsAccount(
            key: try AccountKey("fedcba9876543210fedcba9876543210"), userId: try UserId("@ben:matrix.example.net"), displayName: UserText("Ben Ortiz"),
            access: .member)
        otherAva = SettingsAccount(
            key: try AccountKey("aaaaaaaaaaaaaaaabbbbbbbbbbbbbbbb"), userId: try UserId("@ava:work.example.com"), displayName: UserText("Ava Chen"), access: .member)
    }

    /// The list and the column share one opaque `cardBackground`: no view in the window is a visual effect view or a
    /// split view, nothing under the list allows vibrancy, and the band between the selections' end and the column's
    /// text is the surface's colour from top to bottom, so no divider, border or shadow is drawn.
    @Test(arguments: [DesignAppearance.light, .dark])
    func paneListSitsFlatOnTheContentsSurface(in appearance: DesignAppearance) throws {
        // Arrange
        let hosted = Hosted(model: Self.model(accounts: [ava], choosing: .notifications), appearance: appearance)
        defer { hosted.window.close() }

        // Act
        let views = Self.descendants(of: hosted.root)
        let listViews = Self.descendants(of: hosted.columns.list.view) + [hosted.columns.list.view]
        let image = try hosted.snapshot()
        let card = FabricColor.resolved(.cardBackground, in: appearance).hex
        let height = hosted.root.bounds.height
        let band = stride(from: 222.0, through: 250.0, by: 1).flatMap { x in stride(from: 4.0, to: height - 4, by: 8).map { CGPoint(x: x, y: $0) } }
        let lowerList = image.colour(at: CGPoint(x: 100, y: height - 20))

        // Assert
        #expect(!views.contains { $0 is NSVisualEffectView })
        #expect(!views.contains { $0 is NSSplitView })
        #expect(listViews.filter(\.allowsVibrancy).map { "\(type(of: $0))" } == [])
        #expect(Self.near(lowerList, card), "\(String(lowerList, radix: 16))")
        #expect(band.filter { !Self.near(image.colour(at: $0), card) } == [])
    }

    /// Hovering a different row must not replace the selection or leave a fill on quiet rows.
    @Test(arguments: [DesignAppearance.light, .dark])
    func hoverKeepsTheChosenRowDistinct(in appearance: DesignAppearance) throws {
        // Arrange
        let hosted = Hosted(model: Self.model(accounts: [ava], choosing: .notifications), appearance: appearance)
        defer { hosted.window.close() }
        let hovered = try hosted.row(.pane(.appearance))
        let row = try #require(hosted.columns.list.table.rowView(atRow: hovered, makeIfNecessary: true))
        let entered = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        func fill(_ pane: SettingsPaneKind, in image: Snapshot) throws -> UInt32 {
            let top = hosted.top(of: try hosted.row(.pane(pane)))
            return image.colour(at: CGPoint(x: 200, y: top + 16))
        }

        // Act
        row.mouseEntered(with: entered)
        let during = try hosted.snapshot()
        row.mouseExited(with: entered)
        let after = try hosted.snapshot()

        // Assert
        let card = FabricColor.resolved(.cardBackground, in: appearance).hex
        let blue = FabricColor.resolved(.prefsNavChosen, in: appearance).hex
        let grey = FabricColor.resolved(.prefsNavHover, in: appearance).hex
        #expect(try Self.near(fill(.notifications, in: during), blue))
        #expect(try Self.near(fill(.appearance, in: during), grey))
        #expect(try Self.near(fill(.calls, in: during), card))
        #expect(try Self.near(fill(.appearance, in: after), card))
    }

    /// The selected Privacy & security padlock keeps at least 3:1 contrast as the rail loses and regains emphasis.
    /// Offscreen no window reports Increase Contrast, so the rail resolves its inks in the appearance the window has.
    @Test(arguments: DesignAppearance.allCases)
    func selectedPrivacyGlyphFollowsItsTitleOnTheInactivePlate(in appearance: DesignAppearance) throws {
        // Arrange
        let hosted = Hosted(model: Self.model(accounts: [ava], choosing: .privacyAndSecurity), appearance: appearance)
        defer { hosted.window.close() }
        let list = hosted.columns.list
        let top = hosted.top(of: try hosted.row(.pane(.privacyAndSecurity)))
        let shown = DesignAppearance(hosted.window.effectiveAppearance)
        let activeInk = FabricColor.resolved(.prefsNavSelectedText, in: shown)
        let inactiveInk = FabricColor.resolved(.nameText, in: shown)

        // Act
        let samples = try [WindowKeyState.key, .notKey, .key].map { state in
            list.keyState = state
            let image = try hosted.snapshot()
            let fill = SRGBValue(hex: image.colour(at: CGPoint(x: 190, y: top + 16)))
            let glyph = stride(from: 24.0, through: 41.0, by: 0.5).flatMap { x in
                stride(from: top + 6, through: top + 26, by: 0.5).map { y in
                    SRGBValue(hex: image.colour(at: CGPoint(x: x, y: y)))
                }
            }
            return (state: state, fill: fill, glyph: glyph)
        }

        // Assert
        #expect(samples.count == 3)
        for sample in samples {
            let ink = sample.state == .key ? activeInk : inactiveInk
            #expect(sample.glyph.contains { $0.deltaE(to: ink) < 5 })
            #expect((sample.glyph.map { $0.contrast(with: sample.fill) }.max() ?? 0) >= 3)
        }
        #expect(samples.first?.fill == samples.last?.fill)
        #expect(samples.first { $0.state == .notKey }?.fill != samples.first?.fill)
    }

    /// Up and Down choose the next or previous account or pane row at once, stopping on
    /// Add Account…, which takes Slack's focus look (a 1 pt `prefsNavFocusRing` line inside a 3 pt `prefsNavFocusHalo`
    /// halo) and leaves the selection as it was; they stay at either end. The line as drawn stands at least 3:1 off the
    /// card, in dark as in light, where the selection's dark blue would not, and neither the line nor the halo is the
    /// selection's blue, so the focus never reads as a second selection. The keyboard's move draws a white ring inside
    /// the chosen pill, which a list not moved by the keyboard and a window that is not key never draw.
    @Test(arguments: [DesignAppearance.light, .dark])
    func upAndDownStopOnAddAccountAndMoveTheSelectionWithAFocusRing(in appearance: DesignAppearance) throws {
        // Arrange
        let model = Self.model(accounts: [ava], choosing: .account(ava.key, tab: .accountInformation))
        let hosted = Hosted(model: model, appearance: appearance)
        defer { hosted.window.close() }
        let table = hosted.columns.list.table
        let ringPoint = { (row: Int) in CGPoint(x: 18.5, y: hosted.top(of: row) + 16) }
        let commandRingPoint = { (row: Int) in CGPoint(x: 19.5, y: hosted.top(of: row) + 16) }
        let commandHaloPoint = { (row: Int) in CGPoint(x: 17.5, y: hosted.top(of: row) + 16) }
        let addAccount = try hosted.row(.addAccount)
        let blue = FabricColor.resolved(.prefsNavChosen, in: appearance).hex
        let outline = FabricColor.resolved(.prefsNavSelectedText, in: appearance).hex
        let focusBlue = FabricColor.resolved(.prefsNavFocusRing, in: appearance).hex
        let focusHalo = FabricColor.resolved(.prefsNavFocusHalo, in: appearance).hex
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        let before = try hosted.snapshot().colour(at: ringPoint(0))

        // Act
        table.keyDown(with: try Self.arrow(.downArrow))
        let onAddAccount = (pane: model.pane.row, rested: table.keyboardCommandRow)
        let addAccountImage = try hosted.snapshot()
        let commandRing = addAccountImage.colour(at: commandRingPoint(addAccount))
        let commandHalo = addAccountImage.colour(at: commandHaloPoint(addAccount))
        let chosenRingWhileResting = addAccountImage.colour(at: ringPoint(0))
        table.keyDown(with: try Self.arrow(.downArrow))
        let afterDown = model.pane.row
        let ringed = try hosted.snapshot().colour(at: ringPoint(try hosted.row(.pane(.notifications))))
        table.keyDown(with: try Self.arrow(.upArrow))
        let backOnAddAccount = (pane: model.pane.row, rested: table.keyboardCommandRow)
        table.keyDown(with: try Self.arrow(.upArrow))
        let afterUp = model.pane.row
        table.keyDown(with: try Self.arrow(.upArrow))
        let atTop = model.pane.row
        for _ in 0...table.numberOfRows {
            table.keyDown(with: try Self.arrow(.downArrow))
        }
        let atBottom = model.pane.row
        hosted.columns.list.keyState = .notKey
        let notKey = try hosted.snapshot().colour(at: ringPoint(table.selectedRow))

        // Assert
        #expect(onAddAccount.pane == .account(ava.key))
        #expect(onAddAccount.rested == addAccount)
        #expect(Self.near(commandRing, focusBlue, within: 24), "\(String(commandRing, radix: 16))")
        #expect(SRGBValue(hex: commandRing).contrast(with: card) >= 3, "\(String(commandRing, radix: 16))")
        #expect(Self.near(commandHalo, focusHalo, within: 8), "\(String(commandHalo, radix: 16))")
        #expect(!Self.near(commandRing, blue, within: 8) && !Self.near(commandHalo, blue, within: 24), "the focus reads as the selection's blue")
        #expect(Self.near(chosenRingWhileResting, blue))
        #expect(afterDown == .pane(.notifications))
        #expect(backOnAddAccount.pane == .pane(.notifications))
        #expect(backOnAddAccount.rested == addAccount)
        #expect(afterUp == .account(ava.key))
        #expect(atTop == .account(ava.key))
        #expect(atBottom == .pane(.advanced))
        #expect(Self.near(before, blue))
        #expect(Self.near(ringed, outline))
        #expect(!Self.near(notKey, outline))
    }

    /// Add Account… opens sign-in from the keyboard (Return or Space once the arrows rest on it) and from VoiceOver's
    /// press. Return on an ordinary row opens the selected pane (DESIGN.md 3.24, "Add Account…").
    @Test func addAccountRowOpensSignIn() throws {
        // Arrange
        let model = Self.model(accounts: [ava], choosing: .calls)
        var added = 0
        let hosted = Hosted(model: model, appearance: .light) { added += 1 }
        defer { hosted.window.close() }
        let table = hosted.columns.list.table
        let addAccount = try hosted.row(.addAccount)
        let calls = try hosted.row(.pane(.calls))

        // Act
        let returnBeforeResting = try Self.key("\r", code: 36)
        var opened: [SettingsPaneRow] = []
        table.pressChoice = { opened.append(model.pane.row) }
        let (_, returnBeeps) = AppKitBeeps.expecting {
            table.keyDown(with: returnBeforeResting)
        }
        let beforeResting = added
        for _ in 0..<calls {
            table.keyDown(with: try Self.arrow(.upArrow))
        }
        table.keyDown(with: try Self.arrow(.downArrow))
        let rested = table.keyboardCommandRow
        table.keyDown(with: try Self.key("\r", code: 36))
        let afterReturn = added
        table.keyDown(with: try Self.key(" ", code: 49))
        let afterSpace = added
        var answered: [@MainActor () -> Void] = []
        table.afterAnswering = { answered.append($0) }
        let row = hosted.elements.first { $0.accessibilityLabel() == "Add Account…" }
        let pressed = row?.accessibilityPerformPress()
        let beforeAnswer = added
        answered.forEach { $0() }

        // Assert
        #expect(beforeResting == 0)
        #expect(opened == [.pane(.calls)] && returnBeeps.isEmpty)
        #expect(rested == addAccount)
        #expect(afterReturn == 1)
        #expect(afterSpace == 2)
        #expect(pressed == true)
        #expect(row?.accessibilityRole() == .button)
        #expect(beforeAnswer == 2)
        #expect(added == 3)
        #expect(model.pane.row == .account(ava.key))
    }

    /// The keyboard resting on Add Account… stays on Add Account… when an account signs in or out above it: the ring
    /// draws on Add Account… in its new place and never on the account that took its old one, Up from there chooses the
    /// account just above it, Return opens that account, and after a sign-out the keyboard is on Add Account….
    /// The moved ring stands at least 3:1 off the card in light and dark.
    @Test(arguments: [DesignAppearance.light, .dark])
    func keyboardOnAddAccountFollowsItWhenAccountsChange(in appearance: DesignAppearance) throws {
        // Arrange
        let model = Self.model(accounts: [ava], choosing: .account(ava.key, tab: .accountInformation))
        var added = 0
        let hosted = Hosted(model: model, appearance: appearance) { added += 1 }
        defer { hosted.window.close() }
        let table = hosted.columns.list.table
        let ringPoint = { (row: Int) in CGPoint(x: 19.5, y: hosted.top(of: row) + 16) }
        let focusBlue = FabricColor.resolved(.prefsNavFocusRing, in: appearance).hex
        let card = FabricColor.resolved(.cardBackground, in: appearance).hex
        table.keyDown(with: try Self.arrow(.downArrow))
        let restedAlone = table.keyboardCommandRow

        // Act
        model.showAccounts([ava, ben])
        hosted.columns.list.refresh()
        let afterSignIn = (rested: table.keyboardCommandRow, addAccount: try hosted.row(.addAccount))
        let image = try hosted.snapshot()
        let ringOnAddAccount = image.colour(at: ringPoint(afterSignIn.addAccount))
        let ringOnBen = image.colour(at: ringPoint(try hosted.row(.account(ben.key))))
        table.keyDown(with: try Self.arrow(.upArrow))
        let afterUp = (pane: model.pane.row, rested: table.keyboardCommandRow)
        let returnOnBen = try Self.key("\r", code: 36)
        var opened: [SettingsPaneRow] = []
        table.pressChoice = { opened.append(model.pane.row) }
        let (_, returnOnBenBeeps) = AppKitBeeps.expecting {
            table.keyDown(with: returnOnBen)
        }
        let afterReturnOnBen = added
        table.keyDown(with: try Self.arrow(.downArrow))
        model.accountLeft(ben.key)
        hosted.columns.list.refresh()
        let afterSignOut = (rested: table.keyboardCommandRow, addAccount: try hosted.row(.addAccount))

        // Assert
        #expect(restedAlone == 1)
        #expect(afterSignIn.addAccount == 2)
        #expect(afterSignIn.rested == afterSignIn.addAccount)
        #expect(Self.near(ringOnAddAccount, focusBlue, within: 24), "\(String(ringOnAddAccount, radix: 16))")
        #expect(SRGBValue(hex: ringOnAddAccount).contrast(with: SRGBValue(hex: card)) >= 3, "\(String(ringOnAddAccount, radix: 16))")
        #expect(Self.near(ringOnBen, card), "\(String(ringOnBen, radix: 16))")
        #expect(afterUp.pane == .account(ben.key))
        #expect(afterUp.rested == nil)
        #expect(afterReturnOnBen == 0)
        #expect(opened == [.account(ben.key)] && returnOnBenBeeps.isEmpty)
        #expect(afterSignOut.addAccount == 1)
        #expect(afterSignOut.rested == afterSignOut.addAccount)
    }

    /// Show an address to distinguish namesakes, a guest label for guests, and give an unambiguous name the full row.
    @Test func accountRowsDisambiguateOnlyWhereNeeded() throws {
        // Arrange
        let noor = SettingsAccount(
            key: try AccountKey("11112222333344445555666677778888"), userId: try UserId("@noor:example.org"), displayName: UserText("Noor Haddad"),
            access: .member)
        let guest = SettingsAccount(
            key: try AccountKey("99990000aaaabbbbccccddddeeeeffff"), userId: try UserId("@guest42:example.org"), displayName: UserText("Visitor"),
            access: .guest)
        let hosted = Hosted(model: Self.model(accounts: [noor, guest, ava, otherAva], choosing: .notifications), appearance: .light)
        defer { hosted.window.close() }
        let table = hosted.columns.list.table

        // Act
        let cells = (0..<4).map { table.view(atColumn: 0, row: $0, makeIfNecessary: true) ?? NSView() }
        let texts = cells.map { cell in
            Self.descendants(of: cell).compactMap { $0 as? NSTextField }.filter { !$0.isHidden && $0.frame.width > 0 }
                .map { field in (field.stringValue, field.attributedStringValue.size().width <= field.frame.width) }
        }
        let labels = hosted.elements.compactMap { $0.accessibilityLabel() }

        // Assert
        #expect(texts[0].map(\.0) == ["Noor Haddad"])
        #expect(texts[0].allSatisfy { $0.1 })
        #expect(texts[1].map(\.0) == ["Visitor", "Guest"])
        #expect(texts[2].map(\.0) == ["Ava Chen", "@ava:example.org"])
        #expect(texts[3].map(\.0) == ["Ava Chen", "@ava:work.example.com"])
        #expect(cells[0].toolTip == "@noor:example.org")
        #expect(labels.first == "Noor Haddad, @noor:example.org, account")
    }

    /// `settingsBadgesAreSlacksBlue` (3.24, Badges): on rows that are not chosen, the unverified-Mac dot is
    /// `securityMark` and the Agents count's capsule `prefsNavSelected`, Slack's own blues, never the system accent, in
    /// light and dark.
    @Test(arguments: [DesignAppearance.light, .dark])
    func settingsBadgesAreSlacksBlue(in appearance: DesignAppearance) throws {
        // Arrange
        let model = Self.model(accounts: [ava], choosing: .calls)
        model.showBadges(SettingsBadges(pendingAgentRequests: 1, macUnverified: true))
        let hosted = Hosted(model: model, appearance: appearance)
        defer { hosted.window.close() }

        // Act
        let badges = Self.descendants(of: hosted.columns.list.table).compactMap { $0 as? SettingsCountBadgeView }.filter { !$0.isHidden }
        let dot = try #require(badges.first { $0.frame.width == 8 })
        let capsule = try #require(badges.first { $0.frame.width > 8 })
        let dotCentre = try PixelGrid(try GalleryRenderer.bitmap(of: dot)).colour(atPoint: CGPoint(x: 4, y: 4)).hex
        let capsuleGrid = try PixelGrid(try GalleryRenderer.bitmap(of: capsule))
        var capsuleInk: [UInt32] = []
        for x in 0..<capsuleGrid.width {
            for y in 0..<capsuleGrid.height where capsuleGrid[x: x, y: y].alpha > 0.99 {
                capsuleInk.append(capsuleGrid.hex(x: x, y: y))
            }
        }
        let capsuleBlue = FabricColor.resolved(.prefsNavSelected, in: appearance).hex

        // Assert
        #expect(Self.near(dotCentre, FabricColor.resolved(.securityMark, in: appearance).hex, within: 3), "\(String(dotCentre, radix: 16))")
        #expect(capsuleInk.contains { Self.near($0, capsuleBlue, within: 3) }, "\(Set(capsuleInk).map { String($0, radix: 16) })")
    }

    /// Mistake: a badge change rebuilt every row of the pane list (B-35): one `reloadData()` dropped each visible row's
    /// view and its hover with it. When only the Agents count changes, the Agents row alone is drawn again with the new
    /// count, and every other row, the accounts' and Privacy & security's dot included, keeps the view it had.
    @Test func aBadgeChangeRedrawsOnlyTheRowWhoseBadgeChanged() throws {
        // Arrange
        let model = Self.model(accounts: [ava], choosing: .calls)
        model.showBadges(SettingsBadges(pendingAgentRequests: 1, macUnverified: true))
        let hosted = Hosted(model: model, appearance: .light)
        defer { hosted.window.close() }
        let list = hosted.columns.list
        let agents = try hosted.row(.pane(.agents))
        let before = (0..<list.table.numberOfRows).map { list.table.view(atColumn: 0, row: $0, makeIfNecessary: false) }

        // Act
        model.showBadges(SettingsBadges(pendingAgentRequests: 2, macUnverified: true))
        list.refresh()
        hosted.root.layoutSubtreeIfNeeded()
        let after = (0..<list.table.numberOfRows).map { list.table.view(atColumn: 0, row: $0, makeIfNecessary: false) }
        let count = Self.descendants(of: try #require(after[agents])).compactMap { $0 as? SettingsCountBadgeView }.first { !$0.isHidden }

        // Assert
        #expect(before.count == after.count && before.allSatisfy { $0 != nil })
        let kept = before.indices.filter { $0 != agents && before[$0] === after[$0] }
        #expect(kept.count == before.count - 1, "rows drawn again: \(before.indices.filter { before[$0] !== after[$0] })")
        #expect(before[agents] !== after[agents])
        #expect(count?.digitsLabel.stringValue == "2")
    }

    @Test(arguments: Channel.real)
    func agentsIsHiddenFromSettingsNavigation(channel: Channel) throws {
        let memory = MemorySettingsMemory()
        memory.lastRow = .pane(.agents)
        let model = SettingsModel(memory: memory, channel: channel)
        model.showAccounts([ava])
        let hosted = Hosted(model: model, appearance: .dark)
        defer { hosted.window.close() }
        let list = hosted.columns.list
        #expect(model.pane == .notifications)
        #expect(!list.rows.contains(.pane(.agents)))
        #expect(list.rows.contains(.pane(.storage)))
        #expect(!hosted.elements.contains { $0.accessibilityLabel()?.hasPrefix("Agents") == true })

        if channel == .release, let folder = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"], !folder.isEmpty {
            let bitmap = try GalleryRenderer.bitmap(of: list.view)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: folder, directoryHint: .isDirectory).appending(path: "settings-navigation.png"))
        }

        model.open(.appearance)
        let request = SettingsPane.agents(request: RequestCode("K7Q-42F"))
        model.open(request)
        list.refresh()
        #expect(model.pane == request)
        #expect(!list.rows.contains(.pane(.agents)))
        #expect(memory.lastRow == .pane(.appearance))
        model.close()
        #expect(model.pane == .appearance)
    }

    /// Only the chosen row in a key window inverts its count. An absent count leaves the label and badge hidden.
    @Test(arguments: [DesignAppearance.light, .dark])
    func selectedCountKeepsItsFullValueAndFollowsTheWindowKeyState(appearance: DesignAppearance) throws {
        // Arrange
        let model = Self.model(accounts: [ava], choosing: .agents(request: nil))
        model.showBadges(SettingsBadges(pendingAgentRequests: 1234, macUnverified: false))
        let hosted = Hosted(model: model, appearance: appearance)
        defer { hosted.window.close() }
        let list = hosted.columns.list
        let point = CGPoint(x: 3, y: 9)

        // Act
        let selected = try #require(Self.descendants(of: list.table).compactMap { $0 as? SettingsCountBadgeView }.first { !$0.isHidden })
        let selectedFrame = selected.frame
        let selectedFill = try PixelGrid(GalleryRenderer.bitmap(of: selected)).colour(atPoint: point)
        let selectedText = selected.digitsLabel.stringValue
        let spoken = hosted.elements.compactMap { $0.accessibilityLabel() }.first { $0.hasPrefix("Agents,") }
        list.keyState = .notKey
        hosted.root.layoutSubtreeIfNeeded()
        let inactiveFill = try PixelGrid(GalleryRenderer.bitmap(of: selected)).colour(atPoint: point)
        model.showBadges(.none)
        list.refresh()
        hosted.root.layoutSubtreeIfNeeded()
        let hasBadgeAfterClearing = Self.descendants(of: list.table).contains { $0 is SettingsCountBadgeView && !$0.isHidden }
        let spokenAfterClearing = hosted.elements.compactMap { $0.accessibilityLabel() }.first { $0.hasPrefix("Agents") }

        // Assert
        #expect(selectedFrame.height == 18 && selectedFrame.width > 18)
        #expect(selectedText == "1234")
        #expect(spoken?.contains("1234") == true)
        #expect(selectedFill.deltaE(to: FabricColor.resolved(.prefsNavSelectedText, in: appearance)) < 3)
        #expect(inactiveFill.deltaE(to: FabricColor.resolved(.prefsNavSelected, in: appearance)) < 3)
        #expect(!hasBadgeAfterClearing)
        #expect(spokenAfterClearing == "Agents")
    }

    /// A scheduled press follows the account or pane when the list's indices shift and ignores a removed account.
    @Test(arguments: DesignAppearance.allCases)
    func accessiblePressKeepsItsIdentityAcrossASettingsListReload(appearance: DesignAppearance) throws {
        // Arrange
        let model = Self.model(accounts: [ava, ben, otherAva], choosing: .appearance)
        let hosted = Hosted(model: model, appearance: appearance)
        defer { hosted.window.close() }
        let list = hosted.columns.list
        var answered: [@MainActor () -> Void] = []
        list.table.afterAnswering = { answered.append($0) }

        // Act
        let benRow = try hosted.row(.account(ben.key))
        let benElement = try #require(list.table.element(ofRow: benRow))
        let acceptedBen = benElement.accessibilityPerformPress()
        model.showAccounts([ben, otherAva])
        let answerAfterShift = try #require(answered.first)
        answerAfterShift()
        answered.removeFirst()
        let afterShift = model.pane.row
        model.select(.appearance)
        list.refresh()
        let otherRow = try hosted.row(.account(otherAva.key))
        let otherElement = try #require(list.table.element(ofRow: otherRow))
        otherElement.setAccessibilitySelected(true)
        model.showAccounts([ben])
        let answerAfterRemoval = try #require(answered.first)
        answerAfterRemoval()
        answered.removeFirst()
        let afterRemoval = model.pane.row
        let callsRow = try hosted.row(.pane(.calls))
        let callsElement = try #require(list.table.element(ofRow: callsRow))
        let acceptedCalls = callsElement.accessibilityPerformPress()
        model.showAccounts([ava, ben])
        let answerAfterCallsMoved = try #require(answered.first)
        answerAfterCallsMoved()
        answered.removeFirst()
        let afterCallsMoved = model.pane.row

        // Assert
        #expect(acceptedBen && afterShift == .account(ben.key))
        #expect(afterRemoval == .pane(.appearance))
        #expect(acceptedCalls && afterCallsMoved == .pane(.calls))
        #expect(answered.isEmpty)
    }

    /// VoiceOver reads the list as "Settings sections" with one row for each account, Add Account… and each pane, in
    /// order; exactly the chosen row reads as selected, and pressing Add Account… opens sign-in
    /// and keeps the selection.
    @Test func voiceOverReadsEveryAccountAndPaneInTheList() throws {
        // Arrange
        let model = Self.model(accounts: [ava, ben], choosing: .agents(request: nil))
        model.showBadges(SettingsBadges(pendingAgentRequests: 1, macUnverified: true))
        var added = 0
        let hosted = Hosted(model: model, appearance: .light) { added += 1 }
        defer { hosted.window.close() }
        let table = hosted.columns.list.table
        var answered: [@MainActor () -> Void] = []
        table.afterAnswering = { answered.append($0) }

        // Act
        let rows = hosted.elements
        let labels = rows.map { $0.accessibilityLabel() ?? "" }
        let roles = rows.map { $0.accessibilityRole() }
        let selected = rows.filter { $0.isAccessibilitySelected() }.map { $0.accessibilityLabel() ?? "" }
        let pressed = rows.first { $0.accessibilityLabel() == "Add Account…" }?.accessibilityPerformPress()
        answered.forEach { $0() }
        answered = []
        let chose = rows.first { $0.accessibilityLabel() == "Calls" }?.accessibilityPerformPress()
        let paneBeforeAnswer = model.pane
        answered.forEach { $0() }
        let selectedAfter = rows.filter { $0.isAccessibilitySelected() }.map { $0.accessibilityLabel() ?? "" }

        // Assert
        #expect(table.numberOfRows == labels.count)
        #expect(table.accessibilityLabel() == "Settings sections")
        #expect(table.accessibilityRole() == .list)
        #expect(
            labels == [
                "Ava Chen, @ava:example.org, account", "Ben Ortiz, @ben:matrix.example.net, account", "Add Account…", "Notifications", "Appearance",
                "Messages & media", "Accessibility", "Keyboard Shortcuts", "Calls", "Privacy & security, this Mac isn't verified", "Agents, 1 request waiting",
                "Storage", "Sync", "Software Updates", "Advanced",
            ])
        #expect(roles == [.cell, .cell, .button] + Array(repeating: .cell, count: SettingsPaneKind.allCases.count))
        #expect(selected == ["Agents, 1 request waiting"])
        #expect(pressed == true)
        #expect(added == 1)
        #expect(chose == true)
        #expect(paneBeforeAnswer == .agents(request: nil))
        #expect(model.pane == .calls)
        #expect(selectedAfter == ["Calls"])
    }

    /// Each kind of server sign-out notice (H-4) sits under the account rows and before Add Account…: the address over its
    /// sentence, read by VoiceOver as text, never chosen, drawn whole within its row (no line cut off) with its button
    /// under it: Stop Trying while Fabric keeps trying, Dismiss for "Fabric could not end this Mac's session at the server.
    /// Remove it from Sessions on another device." and for a session that cannot be ended from this Mac. The button tells
    /// the model which notice it ended, and a notice goes once the model no longer lists it. The button is reached as a
    /// person and VoiceOver reach it, in the cell the window shows (taken from the row view the table placed, since a
    /// cell the table makes on request may be one it never places): a click at its centre lands on it (the content view's
    /// superview is the window's frame view, so window coordinates are what its hit test takes), and the row's element
    /// lists its cell, the element VoiceOver reads for a button, as a button whose assistive press reaches the model (the
    /// row once took every click inside it and its cell hid the button, so it could be neither clicked, read nor
    /// pressed). The press's own answer is not read: AppKit answers false for a button it pressed.
    @Test(arguments: SignOutNoticeKind.allCases)
    func aSignOutNoticeIsDrawnWholeWithItsButton(_ kind: SignOutNoticeKind) throws {
        // Arrange
        let model = Self.model(accounts: [ava], choosing: .account(ava.key, tab: .accountInformation))
        let carol = SignOutNotice(account: try AccountKey(String(repeating: "c", count: 32)), user: try UserId("@carol:example.org"), kind: kind)
        model.showSignOutNotices([carol])
        var pressed: [(AccountKey, SignOutNoticeKind)] = []
        model.signOutNoticePressed = { pressed.append(($0, $1)) }
        let hosted = Hosted(model: model, appearance: .light)
        defer { hosted.window.close() }
        let table = hosted.columns.list.table
        let notice = "@carol:example.org\n" + SettingsCopy.signOutNotice(kind)

        // Act
        let rows = hosted.columns.list.rows
        let index = try hosted.row(.signOutNotice(carol))
        let row = try #require(hosted.elements.first { $0.accessibilityLabel() == notice })
        let cell = try #require(table.rowView(atRow: index, makeIfNecessary: false)?.view(atColumn: 0) as? NSView)
        cell.layoutSubtreeIfNeeded()
        let field = try #require(Self.descendants(of: cell).compactMap { $0 as? NSTextField }.first { $0.stringValue == notice })
        let needed = field.sizeThatFits(NSSize(width: field.frame.width, height: .greatestFiniteMagnitude)).height
        let button = try #require(Self.descendants(of: cell).compactMap { $0 as? NSButton }.first)
        let labels = hosted.elements.map { $0.accessibilityLabel() ?? "" }
        let chosen = hosted.columns.list.tableView(table, shouldSelectRow: index)
        let root = try #require(hosted.window.contentView)
        let hit = root.hitTest(button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
        let reached = (row.accessibilityChildren() ?? []).compactMap { $0 as? NSButtonCell }
        let pressable = try #require(reached.first)
        let readable = reached.count == 1 && pressable === button.cell && pressable.isAccessibilityElement()
            && pressable.accessibilityRole() == .button && (pressable.accessibilityParent() as? NSView) === row
        _ = pressable.accessibilityPerformPress()
        model.showSignOutNotices([])
        hosted.columns.list.refresh()
        let after = hosted.columns.list.rows

        // Assert
        #expect(Array(rows.prefix(3)) == [.account(ava.key), .signOutNotice(carol), .addAccount])
        #expect(labels.prefix(3) == ["Ava Chen, @ava:example.org, account", notice, "Add Account…"])
        #expect(!chosen)
        #expect(needed <= field.frame.height + 0.5, "the notice needs \(needed) pt and has \(field.frame.height) pt")
        #expect(field.frame.minY >= 0 && field.frame.maxY <= cell.bounds.height)
        #expect(button.title == (kind == .stillTrying ? "Stop Trying" : "Dismiss"))
        #expect(button.frame.minY >= 0 && button.frame.maxY <= cell.bounds.height && !button.frame.intersects(field.frame))
        #expect(hit === button, "a click at the button's centre lands on \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
        #expect(readable)
        #expect(pressed.map(\.0) == [carol.account] && pressed.map(\.1) == [kind])
        #expect(!after.contains(.signOutNotice(carol)))
    }

    /// A model showing `accounts` with `pane` chosen.
    static func model(accounts: [SettingsAccount], choosing pane: SettingsPane) -> SettingsModel {
        let model = SettingsModel()
        model.showAccounts(accounts)
        model.select(pane)
        return model
    }

    /// An arrow key's key-down event.
    static func arrow(_ key: NSEvent.SpecialKey) throws -> NSEvent {
        let character = String(Character(UnicodeScalar(UInt16(key.rawValue)) ?? " "))
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: key == .downArrow ? 125 : 126))
    }

    /// A key-down event of `characters` with the virtual key `code`.
    static func key(_ characters: String, code: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// Whether two `0xRRGGBB` colours are within `within` levels in each channel (a colour space's rounding apart).
    static func near(_ one: UInt32, _ other: UInt32, within: Int = 3) -> Bool {
        [16, 8, 0].allSatisfy { shift in abs(Int((one >> UInt32(shift)) & 0xFF) - Int((other >> UInt32(shift)) & 0xFF)) <= within }
    }

    /// Every view under `root`, depth first.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

/// The Settings columns hosted in a borderless window that is never shown, at the size they take under the window's
/// header.
@MainActor
private struct Hosted {
    /// The columns.
    let columns: SettingsColumnsController
    /// Their window.
    let window: NSWindow
    /// The columns' view.
    var root: NSView { columns.view }

    /// The columns over `model` in `appearance`; Add Account… runs `addAccount`.
    init(model: SettingsModel, appearance: DesignAppearance, addAccount: @escaping () -> Void = {}) {
        columns = SettingsColumnsController(model: model, content: SettingsColumnContent(pane: { _ in .line("") }), addAccount: addAccount)
        let size = NSSize(width: SettingsColumnMetrics.windowWidth, height: SettingsColumnMetrics.windowHeight - SettingsModalController.headerHeight)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = columns.view
        columns.view.setFrameSize(size)
        window.layoutIfNeeded()
        columns.list.refresh()
        columns.view.layoutSubtreeIfNeeded()
    }

    /// The elements an assistive application reads inside AppKit's row elements, in row order: one per row that says
    /// something.
    var elements: [NSView] {
        let table = columns.list.table
        return (0..<table.numberOfRows).compactMap { table.element(ofRow: $0) }.filter { $0.isAccessibilityElement() }
    }

    /// The index of `row` in the list.
    func row(_ row: SettingsListRow) throws -> Int {
        try #require(columns.list.rows.firstIndex(of: row))
    }

    /// The top of `row` in the columns' view, from its top edge.
    func top(of row: Int) -> CGFloat {
        let table = columns.list.table
        let rect = table.convert(table.rect(ofRow: row), to: root)
        return root.isFlipped ? rect.minY : root.bounds.height - rect.maxY
    }

    /// The columns as drawn, at 2x in sRGB.
    func snapshot() throws -> Snapshot {
        columns.view.layoutSubtreeIfNeeded()
        let bitmap = try GalleryRenderer.blankBitmap(size: root.bounds.size)
        root.cacheDisplay(in: root.bounds, to: bitmap)
        return Snapshot(grid: try PixelGrid(bitmap))
    }
}

/// A drawing of the columns.
private struct Snapshot {
    /// The pixels.
    let grid: PixelGrid

    /// The colour at `point`, in points from the top left, as `0xRRGGBB`.
    func colour(at point: CGPoint) -> UInt32 {
        grid.colour(atPoint: point).hex
    }
}
