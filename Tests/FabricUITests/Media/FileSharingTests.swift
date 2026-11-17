import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import FabricUI

/// The system's Share submenu over a file (DESIGN.md 3.26.3) and the shared file it offers: building the item asks for
/// nothing; a service loading the item provider's file is what produces it; the service's end (done, failed or cancelled)
/// or the picker reporting no service removes the produced file. No menu is shown and no real service runs: the test
/// loads the provider in process as a service does and calls the session's delegate methods as AppKit does.
@MainActor
@Suite(.scratchDirectory)
struct FileSharingTests {
    /// A shared file whose produce writes `bytes` to a file in `folder` and counts its runs, removing it on removal.
    @MainActor final class Producer {
        /// The produce runs.
        var runs = 0
        /// The file it writes.
        let url: URL
        /// The bytes.
        let bytes = Data("the shared bytes \(UUID().uuidString)".utf8)

        /// A producer writing into `folder`.
        init(folder: URL) {
            url = folder.appending(path: "report.txt", directoryHint: .notDirectory)
        }

        /// The shared file over this producer.
        func file() -> SharedFile {
            SharedFile(name: "report.txt", type: UTType.plainText.identifier) { [self] produced in
                runs += 1
                let url = url
                FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: bytes)
                produced(ProducedFile(url: url) { try? FileManager.default.removeItem(at: url) })
            }
        }

        /// Whether the produced file is on disk.
        var present: Bool {
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        }
    }

    /// The bytes a service reads when it loads `provider`'s file.
    nonisolated static func serviceLoad(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { (read: CheckedContinuation<Data?, Never>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.plainText.identifier) { url, _ in
                read.resume(returning: url.flatMap { try? Data(contentsOf: $0) })
            }
        }
    }

    /// Building the Share item asks for nothing; the item carries its session, whose provider offers the file's type and
    /// name.
    @Test func buildingTheShareItemProducesNothing() throws {
        // Arrange
        let producer = Producer(folder: try TestScratch.newFolder(named: "share"))
        let file = producer.file()

        // Act
        let item = SystemFileSharing().shareMenuItem(for: file)
        let session = item.representedObject as? ShareSession

        // Assert
        #expect(session?.file === file)
        #expect(session?.provider.registeredTypeIdentifiers == [UTType.plainText.identifier])
        #expect(session?.provider.suggestedName == "report.txt")
        #expect(producer.runs == 0)
        #expect(!file.state.asked)
        #expect(!producer.present)
    }

    /// A service loads the file: produced once, read whole; a cancelled service (a failure) removes it, and a later load
    /// gets nothing.
    @Test func aServiceLoadProducesTheFileAndItsCancelRemovesIt() async throws {
        // Arrange
        let producer = Producer(folder: try TestScratch.newFolder(named: "share"))
        let file = producer.file()
        let session = try #require(SystemFileSharing().shareMenuItem(for: file).representedObject as? ShareSession)
        let service = NSSharingService(title: "Stand-in", image: NSImage(), alternateImage: nil) {}

        // Act
        let read = await Self.serviceLoad(session.provider)
        let presentWhileShared = producer.present
        let delegate = session.sharingServicePicker(session.picker, delegateFor: service)
        delegate?.sharingService?(service, didFailToShareItems: [session.provider], error: CocoaError(.userCancelled))
        let presentAfter = producer.present
        let late = await Self.serviceLoad(session.provider)

        // Assert
        #expect(read == producer.bytes)
        #expect(producer.runs == 1)
        #expect(presentWhileShared)
        #expect(delegate === session)
        #expect(!presentAfter)
        #expect(late == nil)
    }

    /// A service that shared the file removes it too.
    @Test func aServiceThatSharedRemovesTheFile() async throws {
        // Arrange
        let producer = Producer(folder: try TestScratch.newFolder(named: "share"))
        let file = producer.file()
        let session = try #require(SystemFileSharing().shareMenuItem(for: file).representedObject as? ShareSession)
        let service = NSSharingService(title: "Stand-in", image: NSImage(), alternateImage: nil) {}

        // Act
        _ = await Self.serviceLoad(session.provider)
        session.sharingService(service, didShareItems: [session.provider])

        // Assert
        #expect(producer.runs == 1)
        #expect(!producer.present)
    }

    /// The picker reports that no service was chosen: the file ends without ever being produced.
    @Test func noServiceChosenEndsTheFileUnproduced() async throws {
        // Arrange
        let producer = Producer(folder: try TestScratch.newFolder(named: "share"))
        let file = producer.file()
        let session = try #require(SystemFileSharing().shareMenuItem(for: file).representedObject as? ShareSession)

        // Act
        session.sharingServicePicker(session.picker, didChoose: nil)
        let late = await Self.serviceLoad(session.provider)

        // Assert
        #expect(producer.runs == 0)
        #expect(late == nil)
        #expect(!producer.present)
    }
}
