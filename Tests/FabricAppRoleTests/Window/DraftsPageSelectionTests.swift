import FabricAppRole
import Testing

/// The Drafts tab's Edit: choosing a draft, choosing all, and deleting the chosen.
struct DraftsPageSelectionTests {
    /// A card's click chooses its draft and a second click lets it go; nothing is chosen outside Edit.
    @Test func toggleChoosesAndLetsGo() {
        var selection = DraftsPageSelection<String>()
        selection.list(["a", "b"])
        selection.toggle("a")
        #expect(selection.chosen.isEmpty)
        selection.begin()
        selection.toggle("a")
        #expect(selection.chosen == ["a"])
        selection.toggle("a")
        #expect(selection.chosen.isEmpty)
    }

    /// The bar's box chooses every listed draft while none is chosen, and again chooses none.
    @Test func selectAllChoosesEveryOneThenNone() {
        var selection = DraftsPageSelection<String>()
        selection.list(["a", "b", "c"])
        selection.begin()
        selection.toggleAll()
        #expect(selection.allChosen)
        #expect(selection.chosen == ["a", "b", "c"])
        selection.toggleAll()
        #expect(selection.chosen.isEmpty)
    }

    /// With some chosen, the bar's ticked box lets them all go.
    @Test func barBoxWithSomeChosenLetsThemGo() {
        var selection = DraftsPageSelection<String>()
        selection.list(["a", "b", "c"])
        selection.begin()
        selection.toggle("b")
        selection.toggleAll()
        #expect(selection.chosen.isEmpty)
    }

    /// Delete takes the chosen in list order and keeps choosing while drafts are left.
    @Test func deleteKeepsChoosingWhileDraftsAreLeft() {
        var selection = DraftsPageSelection<String>()
        selection.list(["a", "b", "c"])
        selection.begin()
        selection.toggle("c")
        selection.toggle("a")
        #expect(selection.chosenInOrder == ["a", "c"])
        #expect(selection.chosen == ["a", "c"])
        selection.list(["b"])
        #expect(selection.editing)
        #expect(selection.listed == ["b"])
        #expect(selection.chosen.isEmpty)
    }

    /// Deleting every draft ends choosing.
    @Test func deletingEveryDraftEndsChoosing() {
        var selection = DraftsPageSelection<String>()
        selection.list(["a", "b"])
        selection.begin()
        selection.toggleAll()
        #expect(selection.chosenInOrder == ["a", "b"])
        #expect(selection.editing)
        selection.list([])
        #expect(!selection.editing)
    }

    /// A chosen draft that leaves the list drops out, and an empty list ends choosing.
    @Test func listingDropsGoneDraftsAndEndsWhenEmpty() {
        var selection = DraftsPageSelection<String>()
        selection.list(["a", "b"])
        selection.begin()
        selection.toggleAll()
        selection.list(["b"])
        #expect(selection.chosen == ["b"])
        selection.list([])
        #expect(!selection.editing)
    }
}
