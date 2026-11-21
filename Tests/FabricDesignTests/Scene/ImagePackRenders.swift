import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Image packs in the assembled window (DESIGN.md C57, C58), light and dark: Design Review's conversation with the
/// sticker picker open from the + circle on Ava's "Team Stickers" pack (whose tab carries Use in All Conversations and
/// Manage Packs…), the message box's `:` list showing an emoji pack's pictures with the pack's name, and the "Stickers and
/// emoji" sheet. A popover, a never-key panel and a sheet are never shown off screen, so each is drawn in the window
/// where it would show: the picker above the +, the list's surface above the box at the frame the panel takes, the sheet
/// at the top of the window as AppKit drops it; then each goes back where it lives. The tab's menu is a system menu,
/// which nothing draws off screen (a test never pops one up): its items are checked, and the render shows its tab.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ImagePackRenders {
    /// The picker's stand-in popover: its content on the card's colour with a hairline edge.
    static func popoverCard(around view: NSView) -> NSView {
        let card = ComposerFillView(fill: .cardBackground, radius: 12, edge: .hairline)
        card.frame = CGRect(origin: .zero, size: view.frame.size)
        view.frame = card.bounds
        card.addSubview(view)
        return card
    }

    /// Renders the window in light and dark as `state`.
    static func renderWindow(_ state: String, size: DesignSize = .standard, in scene: DesignScene, into folder: RenderRunFolder) async throws -> [RenderOutput] {
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            outputs.append(try await scene.render(RenderRequest(key: try RenderKey(surface: "s11", state: state, appearance: appearance, size: size)), into: folder))
        }
        return outputs
    }

    /// The picker open on Team Stickers with its stickers drawn, the `:` list with the emoji pack's pictures, and the
    /// packs sheet dropped from the bottom of the title bar and toolbar (the top of the content layout rect), as AppKit
    /// drops a sheet, each in the window.
    @Test func packSurfacesRenderInTheAssembledWindow() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "image-packs")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.conversation), .row(.accountData)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            let content = try #require(window.window?.contentView)
            let room = try #require(corpus.manifest.rooms[.designReview])
            let images = corpus.stickers.prefix(4).enumerated().map { index, url in
                JSONObject.Member(key: JSONKey(["party_cat", "party_dog", "party_wave", "party_tada"][index]), value: ["url": .string(url), "body": .string("Party \(index + 1)")])
            }
            try await corpus.putState(
                as: .ava, in: room, type: "m.room.image_pack", stateKey: "party",
                content: ["pack": ["display_name": "Party Emoji", "usage": ["emoticon"]], "images": .object(JSONObject(members: images))])
            let packs = corpus.session.surface.imagePacks
            try await scene.settle("both packs in the store", untilAsync: {
                ((try? await packs.available(in: room).packs) ?? []).count >= 2
            })
            await scene.show(room, in: corpus.session)
            try await scene.settle("design-review's composer") { window.pane.composer != nil }
            let composer = try #require(window.pane.composer)
            let plus = window.pane.composerSurface.plusButton
            var outputs: [RenderOutput] = []

            let minimum = try #require(window.window?.minSize)
            let sizes = [("sticker-picker-pack", DesignSize.standard), ("sticker-picker-pack-narrow", DesignSize(width: Int(minimum.width.rounded(.up)), height: DesignSize.standard.height))]
            var menu: [String] = []
            var placements: [(picker: CGRect, pane: CGRect)] = []
            for (state, size) in sizes {
                await scene.operate("scene.size") {
                    window.window?.setContentSize(CGSize(width: CGFloat(size.width), height: CGFloat(size.height)))
                    content.layoutSubtreeIfNeeded()
                }
                await scene.operate("scene.stickers") { window.chooseSticker(for: composer, from: plus) }
                try await scene.settle("the sticker picker") { window.stickerPicker?.pickerView.grid.cells.isEmpty == false }
                let picker = try #require(window.stickerPicker)
                let team = try #require(picker.pickerView.content.shelf.packs.firstIndex { if case .declared(let name) = $0.name { name == UserText("Team Stickers") } else { false } })
                await scene.operate("scene.teamTab") { picker.pickerView.show(.pack(team)) }
                try await scene.settle("the stickers drawn") { picker.pickerView.grid.cells.allSatisfy { $0.picture.image != nil } }
                menu = picker.pickerView.tabs[team + 1].menu?.items.map(\.title) ?? []
                let placed = try #require(picker.placedFrame)
                placements.append((placed, window.pane.view.convert(window.pane.view.bounds, to: nil)))
                let card = Self.popoverCard(around: picker.pickerView)
                card.frame = content.convert(placed, from: nil)
                await scene.operate("scene.placePicker") { content.addSubview(card) }
                outputs += try await Self.renderWindow(state, size: size, in: scene, into: folder)
                await scene.operate("scene.closePicker") {
                    card.removeFromSuperview()
                    picker.close()
                }
            }
            await scene.operate("scene.size") {
                window.window?.setContentSize(CGSize(width: CGFloat(DesignSize.standard.width), height: CGFloat(DesignSize.standard.height)))
                content.layoutSubtreeIfNeeded()
            }

            await ComposerRenders.clear(in: scene, window: window)
            await ComposerRenders.type("Nice :party", in: scene, window: window)
            try await scene.settle("the pack rows") { composer.suggestions.contains { if case .packImage = $0.leading { true } else { false } } }
            let popup = composer.autocompletePopup
            try await scene.settle("the rows' pictures") {
                (0..<popup.table.numberOfRows).allSatisfy { row in
                    (popup.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? SuggestionCell).map { $0.packImage == nil || $0.packImage?.image != nil } ?? true
                }
            }
            let rows = composer.suggestions.map { [$0.title, $0.detail ?? ""] }
            let surface = try #require(composer.autocompletePanel.contentView)
            let panelFrame = try #require(window.window?.convertFromScreen(composer.autocompletePanel.frame))
            let listFrame = content.convert(panelFrame, from: nil)
            await scene.operate("scene.placeList") {
                surface.frame = listFrame
                content.addSubview(surface)
            }
            outputs += try await Self.renderWindow("suggestions-pack-images", in: scene, into: folder)
            await scene.operate("scene.returnList") {
                composer.autocompletePanel.contentView = surface
                composer.dismissSuggestions()
            }
            await ComposerRenders.clear(in: scene, window: window)

            await scene.operate("scene.managePacks") { window.manageImagePacks(returningTo: composer) }
            try await scene.settle("the packs sheet") { window.form?.window.contentViewController is ManagePacksViewController }
            let sheetWindow = try #require(window.form?.window)
            let sheetController = try #require(sheetWindow.contentViewController as? ManagePacksViewController)
            let sheetRows = sheetController.rows.map(\.name.stringValue)
            let sheet = try #require(sheetWindow.contentView)
            sheet.layoutSubtreeIfNeeded()
            let size = sheet.fittingSize
            let layoutTop = content.convert(try #require(window.window?.contentLayoutRect), from: nil)
            let top = content.isFlipped ? layoutTop.minY : layoutTop.maxY - size.height
            let sheetFrame = CGRect(x: (content.bounds.width - size.width) / 2, y: top, width: size.width, height: size.height)
            let sheetCard = ComposerFillView(fill: .cardBackground, radius: 10, edge: .hairline)
            await scene.operate("scene.placeSheet") {
                sheetWindow.contentView = NSView()
                sheetCard.frame = sheetFrame
                sheet.frame = sheetCard.bounds
                sheetCard.addSubview(sheet)
                content.addSubview(sheetCard)
            }
            outputs += try await Self.renderWindow("manage-packs", in: scene, into: folder)
            await scene.operate("scene.closeSheet") {
                sheetCard.removeFromSuperview()
                sheetWindow.contentView = sheet
                sheetController.done.performClick(nil)
            }
            _ = try DesignAudits.write(outputs, surface: "s11-image-packs", context: .other, into: folder)
            return (outputs, menu, rows, sheetRows, placements)
        }

        // Assert
        let (outputs, menu, rows, sheetRows, placements) = run.value
        #expect(outputs.count == 8)
        #expect(placements.count == 2)
        for placement in placements {
            #expect(placement.pane.contains(placement.picker), "the picker \(placement.picker) lies inside the conversation's pane \(placement.pane)")
        }
        #expect(menu == ["Use in All Conversations", "", "Manage Packs…"])
        #expect(rows.contains([":party_cat:", "Party Emoji"]), "\(rows)")
        #expect(sheetRows == ["Team Stickers"])
        for output in outputs.prefix(4) {
            let drawn = RenderedTranscript.drawn(in: output.sidecar)
            #expect(drawn.contains { $0.contains("From") && $0.contains("Design Review") }, "\(output.sidecar.render): \(drawn)")
            #expect(drawn.contains("Stickers aren't encrypted, so your server can see them."), "\(output.sidecar.render): \(drawn)")
        }
        for output in outputs.dropFirst(4).prefix(2) {
            let drawn = RenderedTranscript.drawn(in: output.sidecar)
            #expect(drawn.contains("Custom emoji aren't encrypted, so your server can see them."), "\(output.sidecar.render): \(drawn)")
        }
        for output in outputs.suffix(2) {
            let drawn = RenderedTranscript.drawn(in: output.sidecar)
            #expect(drawn.contains("Stickers and emoji"), "\(output.sidecar.render): \(drawn)")
        }
    }
}
