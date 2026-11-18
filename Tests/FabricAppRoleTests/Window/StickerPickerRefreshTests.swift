import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// The sticker picker's refresh of packs still loading (`StickerPickerRefresh`, DESIGN.md C57): it follows the store's
/// commits while the picker shows, and closing the picker ends that wait at once, so the picker, and the window that
/// opened it, are not held after the close.
///
/// Breakage (recorded 2026-11-18, before this fix): the refresh saw the close only at the next commit, and held the
/// picker and its window until one came.
@MainActor
@Suite
struct StickerPickerRefreshTests {
    /// A picker over packs still loading closes before any commit comes: the refresh leaves the feed at the close, ends
    /// without reading the packs, and the picker is freed. The refresh runs on the main actor in order, so one yield lets
    /// it reach its wait for a commit before the close.
    @Test func closingThePickerEndsTheRefreshWithoutACommit() async {
        // Arrange
        let feed = ChangeFeed()
        let commits = feed.subscribeToEveryCommit()
        var picker: StickerPickerController? = Self.picker()
        picker?.show(from: NSView())
        let freed = WeakPicker(picker)
        let reads = ReadCount()
        let refresh = Task { [picker] in
            guard let picker else {
                return
            }
            await StickerPickerRefresh.follow(commits, in: picker, read: { reads.count += 1; return ImagePackSet(packs: [], incompleteRooms: []) }, content: { _ in Self.content() })
        }
        await Task.yield()
        let followingBeforeClose = feed.subscriberCount

        // Act
        picker?.close()
        let followingAfterClose = feed.subscriberCount
        if followingAfterClose != 0 {
            refresh.cancel()
        }
        await refresh.value
        picker = nil

        // Assert
        #expect(followingBeforeClose == 1)
        #expect(followingAfterClose == 0, "the closed picker's refresh still follows the store")
        #expect(reads.count == 0)
        #expect(freed.isFreed)
    }

    /// A commit while the picker shows reads the packs again and shows them; once none is missing the refresh ends by
    /// itself.
    @Test func aCommitWhileThePickerShowsReadsThePacksUntilNoneIsMissing() async throws {
        // Arrange
        let feed = ChangeFeed()
        let commits = feed.subscribeToEveryCommit()
        let picker = Self.picker()
        picker.show(from: NSView())
        let reads = ReadCount()
        let refresh = Task {
            await StickerPickerRefresh.follow(commits, in: picker, read: { reads.count += 1; return ImagePackSet(packs: [], incompleteRooms: []) }, content: { _ in Self.content() })
        }
        let landed = CommitRecord(commitSeq: try CommitSeq(900), generation: try FabricCore.OwnershipGeneration(1), origin: .otherProcess, changes: .everything)

        // Act
        feed.publish(landed)
        await refresh.value
        let shown = picker.isShown
        picker.close()

        // Assert
        #expect(reads.count == 1)
        #expect(shown)
    }

    /// A picker showing an empty shelf that is still loading, drawn off screen.
    static func picker() -> StickerPickerController {
        StickerPickerController(content: content(), images: NoInlineImages(), presentation: .offscreen(SurfaceRecorder()))
    }

    /// An empty shelf still loading.
    static func content() -> StickerPickerContent {
        StickerPickerContent(shelf: StickerShelf(available: []), recents: [], encrypted: false, locale: Locale(identifier: "en_US"), loading: true)
    }
}

/// How many times the refresh read the packs.
@MainActor
private final class ReadCount {
    /// The reads.
    var count = 0
}

/// A weak reference to a picker.
@MainActor
private struct WeakPicker {
    /// The picker while something holds it.
    weak var picker: StickerPickerController?

    /// A reference to `picker`.
    init(_ picker: StickerPickerController?) {
        self.picker = picker
    }

    /// Whether the picker is gone.
    var isFreed: Bool {
        picker == nil
    }
}

/// A source of inline images that delivers nothing.
private final class NoInlineImages: InlineImageSource {
    /// A token that stands for nothing.
    func subscribe(_ image: InlineImage, pixels: Int, deliver: @escaping (CGImage) -> Void) -> MediaInterestToken {
        MediaInterestToken(value: 0)
    }

    /// Nothing to release.
    func release(_ token: MediaInterestToken) {}
}
