import FabricCore
import FabricPresentation
import Foundation
import Testing

/// The people search lists for the field's text (the owner's report of 2026-11-18: people he never wrote to did not
/// appear): the people this Mac knows first, the homeserver's user directory after a pause in typing, never asked for
/// each letter, and never an answer for a text the field no longer holds. The pause is a gate the test opens; nothing
/// waits on real time.
@MainActor
struct SearchPeopleLookupTests {
    /// Pauses the test ends: each wait holds until released.
    actor HeldPauses {
        /// The waits not released.
        private var waiting: [CheckedContinuation<Void, Never>] = []
        /// The test's waits for a number of held waits.
        private var watchers: [(count: Int, resume: CheckedContinuation<Void, Never>)] = []

        /// Holds until released.
        func wait() async {
            await withCheckedContinuation {
                waiting.append($0)
                wake()
            }
        }

        /// Returns once `count` waits are held.
        func untilHeld(_ count: Int) async {
            guard waiting.count < count else {
                return
            }
            await withCheckedContinuation { watchers.append((count, $0)) }
        }

        /// Resumes the test's waits whose number is held.
        private func wake() {
            let ready = watchers.filter { waiting.count >= $0.count }
            watchers.removeAll { waiting.count >= $0.count }
            ready.forEach { $0.resume.resume() }
        }

        /// Releases every held wait.
        func release() {
            let all = waiting
            waiting = []
            all.forEach { $0.resume() }
        }
    }

    /// A source whose known people answer at once and whose directory answers when the test says, by text, or at once
    /// with no one.
    actor HeldPeople: SearchPeopleSource {
        /// The known people, by text.
        let knownPeople: [String: [SearchPerson]]
        /// Whether the directory answers every ask at once, with no one.
        let atOnce: Bool
        /// The texts the directory was asked for, in order.
        private(set) var asked: [String] = []
        /// The directory asks waiting, by text.
        private var waiting: [String: CheckedContinuation<[SearchPerson]?, Never>] = [:]
        /// The test's waits for a number of asks.
        private var watchers: [(count: Int, resume: CheckedContinuation<Void, Never>)] = []

        /// A source knowing `knownPeople`, whose directory answers at once when `atOnce`.
        init(known knownPeople: [String: [SearchPerson]], atOnce: Bool = false) {
            self.knownPeople = knownPeople
            self.atOnce = atOnce
        }

        /// The known people of `text`.
        func known(matching text: String) async -> [SearchPerson] {
            knownPeople[text] ?? []
        }

        /// Waits for the test's answer for `text`.
        func directory(matching text: String) async -> [SearchPerson]? {
            asked.append(text)
            let ready = watchers.filter { asked.count >= $0.count }
            watchers.removeAll { asked.count >= $0.count }
            ready.forEach { $0.resume.resume() }
            if atOnce {
                return []
            }
            return await withCheckedContinuation { waiting[text] = $0 }
        }

        /// Returns once the directory was asked `count` times.
        func untilAsked(_ count: Int) async {
            guard asked.count < count else {
                return
            }
            await withCheckedContinuation { watchers.append((count, $0)) }
        }

        /// Answers the directory's ask of `text` with `people`.
        func answer(_ text: String, with people: [SearchPerson]?) {
            waiting.removeValue(forKey: text)?.resume(returning: people)
        }
    }

    /// A person.
    static func person(_ local: String, _ name: String, photo: String? = nil) -> SearchPerson {
        SearchPerson(user: try! UserId("@\(local):example.org"), name: name, photo: photo.map { try! MxcUri("mxc:" + "//example.org/\($0)") })
    }

    /// A lookup over `source` whose pause is `pauses`.
    static func lookup(_ source: HeldPeople, _ pauses: HeldPauses) -> SearchPeopleLookup {
        SearchPeopleLookup(source: source, pause: .milliseconds(300)) { _ in
            await pauses.wait()
            try Task.checkCancellation()
        }
    }

    /// Returns once `lookup` lists someone, as its `changed` callback says: the known people land on the main actor after
    /// their read, which a held pause does not wait for (UNSTABLE.txt 07:35: under load the list was read before they landed).
    static func listed(_ lookup: SearchPeopleLookup) async {
        guard lookup.people.isEmpty else {
            return
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var resumed = false
            lookup.changed = {
                guard !resumed, !lookup.people.isEmpty else {
                    return
                }
                resumed = true
                done.resume()
            }
        }
        lookup.changed = {}
    }

    /// Waits until `count` pauses are held.
    static func held(_ count: Int, _ pauses: HeldPauses) async {
        await pauses.untilHeld(count)
    }

    /// Waits until the directory was asked `count` times.
    static func asked(_ count: Int, _ source: HeldPeople) async {
        await source.untilAsked(count)
    }

    /// Three letters typed one after another ask the homeserver once, for the text that rests, though every pause ends.
    /// Fails if the directory is asked for each letter (a pause that ends asks for its own text), or not at all.
    @Test func theDirectoryIsAskedOnceTypingRests() async {
        // Arrange
        let source = HeldPeople(known: [:], atOnce: true)
        let pauses = HeldPauses()
        let lookup = Self.lookup(source, pauses)

        // Act
        for text in ["a", "av", "ava"] {
            lookup.ask(text)
        }
        await Self.held(3, pauses)
        await pauses.release()
        await lookup.settled()
        let asked = await source.asked

        // Assert
        #expect(asked == ["ava"])
        #expect(lookup.directoryAsks == ["ava"])
    }

    /// The people this Mac knows come first and at once; the homeserver's come after them, those already known listed
    /// once, a known person taking the directory's picture. Fails if the directory's people come first, a person is
    /// listed twice, or a known person stays without the picture the directory gave.
    @Test func knownPeopleFirstThenTheHomeserversOthers() async {
        // Arrange
        let ava = Self.person("ava", "Ava Chen")
        let source = HeldPeople(known: ["ava": [ava]])
        let pauses = HeldPauses()
        let lookup = Self.lookup(source, pauses)

        // Act
        lookup.ask("ava")
        await Self.held(1, pauses)
        await Self.listed(lookup)
        let beforeThePause = lookup.people
        await pauses.release()
        await Self.asked(1, source)
        await source.answer("ava", with: [Self.person("avery", "Avery Park", photo: "avery"), Self.person("ava", "Ava Chen", photo: "ava")])
        await lookup.settled()
        let after = lookup.people

        // Assert
        #expect(beforeThePause == [ava])
        #expect(after == [Self.person("ava", "Ava Chen", photo: "ava"), Self.person("avery", "Avery Park", photo: "avery")])
    }

    /// The homeserver's answer for a text the field no longer holds is never listed, even when it comes last. Fails if a
    /// late answer for "av", coming after "ava"'s, shows under "ava".
    @Test func anAnswerForAnOlderTextIsNeverListed() async {
        // Arrange
        let source = HeldPeople(known: [:])
        let pauses = HeldPauses()
        let lookup = Self.lookup(source, pauses)
        lookup.ask("av")
        await Self.held(1, pauses)
        await pauses.release()
        await Self.asked(1, source)

        // Act
        lookup.ask("ava")
        await Self.held(1, pauses)
        await pauses.release()
        await Self.asked(2, source)
        await source.answer("ava", with: [Self.person("ava", "Ava Chen")])
        await source.answer("av", with: [Self.person("avi", "Avi Stone")])
        await lookup.settled()
        let listed = lookup.people

        // Assert
        #expect(listed == [Self.person("ava", "Ava Chen")])
    }

    /// A homeserver that cannot be asked (a guest, a failed request) leaves the known people listed. Fails if the
    /// failure empties the list.
    @Test func aDirectoryThatCannotAnswerLeavesTheKnownPeople() async {
        // Arrange
        let ava = Self.person("ava", "Ava Chen")
        let source = HeldPeople(known: ["ava": [ava]])
        let pauses = HeldPauses()
        let lookup = Self.lookup(source, pauses)

        // Act
        lookup.ask("ava")
        await Self.held(1, pauses)
        await pauses.release()
        await Self.asked(1, source)
        await source.answer("ava", with: nil)
        await lookup.settled()

        // Assert
        #expect(lookup.people == [ava])
    }
}
