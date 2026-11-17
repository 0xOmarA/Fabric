import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Display names and avatars through the app as it ships (PLAN W15.2; trace row CAP-display-names-avatars): the Name
/// field and the photo menu of Settings › Account Information set the user's name and photo, and the timeline of the
/// composed window names and pictures other people by their member events, against tuwunel and a nio Bob. The oracles
/// are tuwunel's profile, media and member state and the member events nio receives.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DisplayNameAvatarCapabilityTests {
    /// Alice types a new name into Account Information's Name field and commits it: tuwunel's profile and her member
    /// event in the shared room carry it, and nio's sync brings Bob her member event with it. Bob then sets a new name
    /// and photo from nio and writes: Alice's open timeline names his new message by the new name and draws the photo
    /// tuwunel's member state names.
    @Test func displayNameSetInSettingsReachesNioAndTuwunelAndNiosNameAndAvatarShowInTheTimeline() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the name field offered") { form.facts.nameEditable }

            // Act
            await app.perform(.setName("Ada Byron"), on: form)
            try await app.settle("the new name in Account Information") { form.facts.displayName == "Ada Byron" }
            let photo = try await scenario.server.upload(CapabilityPictures.png, contentType: "image/png", as: bob.account)
            try await bob.setDisplayName("Robert Ross")
            try await bob.setAvatar(photo)
            let message = try await bob.sendText("New name, new face", to: room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownHeader(of: message)) != nil }
            let header = try app.shownHeader(of: message)

            // Assert
            let profile = try await scenario.server.profile(of: alice.userID, as: alice)
            let aliceMember = try await scenario.server.member(alice.userID, in: room, as: bob.account)
            let aliceAtNio = try await bob.memberEvents(of: alice.userID, in: room).last
            let bobMember = try await scenario.server.member(bob.user, in: room, as: alice)
            #expect(profile.displayName == "Ada Byron")
            #expect(aliceMember.displayName == "Ada Byron")
            #expect(aliceAtNio?.displayName == "Ada Byron")
            #expect(aliceAtNio?.membership == "join")
            #expect(bobMember.displayName == "Robert Ross")
            #expect(bobMember.avatar == photo)
            #expect(header?.senderLabel == .named(UserText("Robert Ross")))
            #expect(header?.senderAvatar?.rawValue == bobMember.avatar)
        }
    }

    /// Alice presses Choose Photo… in Account Information: the open panel offers pictures only and she picks one, which
    /// opens the Photo sheet and publishes nothing yet; Save uploads the square behind its circle, the photo shows its
    /// uploading state, then tuwunel's profile names an uploaded image as her `avatar_url`, which Bob can download, her
    /// member event in the shared room carries it, and nio's sync brings Bob that member event. The app draws the new
    /// photo: Account Information shows its picture, and her own message's row in the timeline names it.
    @Test func avatarChosenInSettingsReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the photo menu offered") { form.facts.photoEditable }
            app.files.picture = try Self.pictureFile()

            // Act
            try await Self.choosePhoto(in: form, app: app)
            let beforeSave = try await scenario.server.profile(of: alice.userID, as: alice)
            let uploading = try await Self.savePhoto(in: form, app: app)
            try await app.send("My new photo")
            try await app.settle("Alice's message placed in her timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "My new photo" }) == true
            }
            let mine = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let served = try await scenario.server.profile(of: alice.userID, as: alice)
            let avatar = try #require(served.avatar)
            try await app.settle("the new photo drawn in Account Information and on her row") {
                form.facts.photo?.rawValue == avatar && form.photoPicture?.photo.rawValue == avatar
                    && (try? app.shownHeader(of: mine))?.senderAvatar?.rawValue == avatar
            }

            // Assert
            let downloaded = try await scenario.server.download(avatar, as: bob.account)
            let aliceMember = try await scenario.server.member(alice.userID, in: room, as: bob.account)
            let aliceAtNio = try await bob.memberEvents(of: alice.userID, in: room).last
            #expect(app.files.pictureAsks == 1)
            #expect(beforeSave.avatar == nil)
            #expect(uploading)
            #expect(form.facts.failures.isEmpty)
            #expect(!form.facts.photoUploading)
            #expect(downloaded.status == 200)
            #expect(downloaded.headers["content-type"]?.hasPrefix("image/") == true)
            #expect(aliceMember.avatar == avatar)
            #expect(aliceAtNio?.avatar == avatar)
            #expect(aliceAtNio?.membership == "join")
            #expect(form.drawnPhoto != nil)
        }
    }

    /// Alice picks a picture with Choose Photo… and presses the Photo sheet's Cancel: the sheet closes with nothing
    /// staged, uploaded or published, so tuwunel's profile keeps no `avatar_url` and Account Information still offers no
    /// Remove Photo; a Save that comes after (Try Again's action, with no sheet showing) has no picture to send.
    @Test func photoSheetsCancelPublishesNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let staging = app.mac.paths.account(session.surface.account.key).stagingFolder.appending("profile-photo").url
            let form = try await app.openAccountInformation()
            try await app.settle("the photo menu offered") { form.facts.photoEditable }
            app.files.picture = try Self.pictureFile()
            try await Self.choosePhoto(in: form, app: app)
            let draft = try #require(form.photoSheet)

            // Act
            await app.perform(.closePhotoSheet, on: form)
            let closed = (sheet: form.photoSheet, uploading: form.facts.photoUploading)
            await app.perform(.savePhoto(draft.openingCrop), on: form)
            let afterSave = (sheet: form.photoSheet, uploading: form.facts.photoUploading)
            try await app.settle("the form at rest") { !form.facts.photoUploading }

            // Assert
            let served = try await scenario.server.profile(of: alice.userID, as: alice)
            let staged = (try? FileManager.default.contentsOfDirectory(atPath: staging.path(percentEncoded: false))) ?? []
            #expect(app.files.pictureAsks == 1)
            #expect(closed.sheet == nil && !closed.uploading)
            #expect(afterSave.sheet == nil && !afterSave.uploading)
            #expect(served.avatar == nil)
            #expect(staged.isEmpty, "\(staged)")
            #expect(!form.facts.hasPhoto && form.facts.photo == nil)
            #expect(form.facts.failures.isEmpty)
        }
    }

    /// Alice sets a photo, then chooses Remove Photo in Account Information: tuwunel's profile and her member event lose
    /// `avatar_url`, nio's sync brings Bob the member event without it, and Account Information draws her monogram again
    /// with Choose Photo… alone in its menu.
    @Test func removePhotoInSettingsReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the photo menu offered") { form.facts.photoEditable }
            app.files.picture = try Self.pictureFile()
            try await Self.choosePhoto(in: form, app: app)
            _ = try await Self.savePhoto(in: form, app: app)
            try await app.settle("Remove Photo offered once the photo is set") { form.facts.hasPhoto && form.facts.photo != nil }
            let set = try await scenario.server.profile(of: alice.userID, as: alice)

            // Act
            await app.perform(.removePhoto, on: form)
            try await app.settle("the photo gone from Account Information") { form.facts.photo == nil && !form.facts.hasPhoto }

            // Assert
            let served = try await scenario.server.profile(of: alice.userID, as: alice)
            let aliceMember = try await scenario.server.member(alice.userID, in: room, as: bob.account)
            let aliceAtNio = try await bob.memberEvents(of: alice.userID, in: room).last
            #expect(set.avatar != nil)
            #expect(served.avatar == nil)
            #expect(aliceMember.avatar == nil)
            #expect(aliceAtNio?.avatar == nil)
            #expect(aliceAtNio?.membership == "join")
            #expect(form.facts.failures.isEmpty)
            #expect(form.drawnPhoto == nil)
        }
    }

    /// A PNG in a scratch folder of its own, as the open panel gives it.
    static func pictureFile() throws -> URL {
        let picture = try TestScratch.newFolder(named: "picked").appending(path: "picked.png")
        try CapabilityPictures.png.write(to: picture)
        return picture
    }

    /// Presses Choose Photo… and settles until the Photo sheet shows the picked picture.
    static func choosePhoto(in form: AccountFormModel, app: CapabilityApp) async throws {
        await app.act { form.choosePhoto(on: nil) }
        try await app.settle("the Photo sheet with the picked picture") { form.photoSheet != nil }
    }

    /// Presses the Photo sheet's Save with the picture centred in the circle; returns whether the photo showed its
    /// uploading state right after, then settles until the upload ended.
    static func savePhoto(in form: AccountFormModel, app: CapabilityApp) async throws -> Bool {
        let draft = try #require(form.photoSheet)
        await app.perform(.savePhoto(draft.openingCrop), on: form)
        let uploading = form.facts.photoUploading && form.photoSheet == nil
        try await app.settle("the photo's upload ended") { !form.facts.photoUploading }
        return uploading
    }
}
