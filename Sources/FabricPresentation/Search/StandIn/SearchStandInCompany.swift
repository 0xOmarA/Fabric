package import FabricCore
package import Foundation
internal import FabricSync

extension SearchStandInCorpus {
    /// A small generated company, Northwind Labs on example.org: seven people, four rooms and a direct conversation,
    /// and nineteen messages about a pricing launch, with threads, files, links and mentions, sent in the fortnight before
    /// `today` in `calendar`. The results page's tests and renders search it until the yardstick's generator (part E)
    /// replaces it. Every name is made up.
    package static func company(today: Date, calendar: Calendar) throws(IdentifierError) -> SearchStandInCorpus {
        let ava = try UserId("@ava:example.org")
        let sara = try UserId("@sara:example.org")
        let daniel = try UserId("@daniel:example.org")
        let maya = try UserId("@maya:example.org")
        let jonah = try UserId("@jonah:example.org")
        let priya = try UserId("@priya:example.org")
        let theo = try UserId("@theo:example.org")
        let people = [
            SearchStandInPerson(user: ava, name: "Ava Chen"),
            SearchStandInPerson(user: sara, name: "Sara Chen", recent: true),
            SearchStandInPerson(user: daniel, name: "Daniel Kim", direct: true, recent: true),
            SearchStandInPerson(user: maya, name: "Maya Patel", recent: true),
            SearchStandInPerson(user: jonah, name: "Jonah Lee"),
            SearchStandInPerson(user: priya, name: "Priya Shah"),
            SearchStandInPerson(user: theo, name: "Théo Martin"),
        ]
        let product = try RoomId("!product:example.org")
        let launch = try RoomId("!launch:example.org")
        let design = try RoomId("!design:example.org")
        let sales = try RoomId("!sales:example.org")
        let direct = try RoomId("!daniel-ava:example.org")
        let rooms = [
            SearchStandInRoom(room: product, name: "product", alias: "product", face: .room, anyoneMayJoin: true, members: 48, encrypted: false, recent: true),
            SearchStandInRoom(room: launch, name: "launch", alias: "launch", face: .room, anyoneMayJoin: true, members: 31, encrypted: false, recent: true),
            SearchStandInRoom(room: design, name: "design-review", alias: "design-review", face: .room, anyoneMayJoin: false, members: 12, encrypted: true),
            SearchStandInRoom(room: sales, name: "sales", alias: "sales", face: .room, anyoneMayJoin: true, members: 22, encrypted: false),
            SearchStandInRoom(room: direct, name: "Daniel Kim", alias: "", face: .person(daniel), anyoneMayJoin: false, members: 2, encrypted: true),
        ]
        let day = calendar.startOfDay(for: today)
        let at: (Int, Int, Int) -> Date = { back, hour, minute in
            calendar.date(byAdding: DateComponents(day: -back, hour: hour, minute: minute), to: day) ?? day
        }
        var counter = 0
        let event: () throws(IdentifierError) -> EventId = {
            counter += 1
            return try EventId("$northwind-\(counter)")
        }
        let rollout = try event()
        let approved = try event()
        let messages: [SearchStandInMessage] = [
            SearchStandInMessage(
                event: rollout, room: product, sender: sara, sent: at(12, 9, 6),
                text:
                    "Pricing rollout confirmed for September 1. The plan covers every region, the sales scripts and the support macros, and new contracts use the updated pricing from launch day. Existing annual customers keep their current rate until renewal, and monthly customers move at their next invoice.",
                files: [SearchAttachment(name: "Pricing-rollout-plan.pdf", kind: .document), SearchAttachment(name: "Annual-renewal-FAQ.pdf", kind: .document)],
                replies: SearchStandInReplies(count: 4, last: at(3, 15, 2), repliers: [jonah, maya, priya, ava]), reacted: true),
            SearchStandInMessage(
                event: approved, room: product, sender: daniel, sent: at(9, 14, 12),
                text: "Finance has approved the pricing update. @Sara @Maya please keep the annual renewal exception explicit in the FAQ.",
                replies: SearchStandInReplies(count: 10, last: at(3, 11, 40), repliers: [maya, sara, ava, jonah]), mentions: [sara, maya]),
            SearchStandInMessage(
                event: try event(), room: launch, sender: maya, sent: at(6, 15, 24),
                text:
                    "September pricing launch update. The customer email is ready for review. The FAQ explains when the new pricing starts and how annual renewals work. https://northwind.example.org/launch/faq",
                files: [
                    SearchAttachment(name: "Customer-FAQ.pdf", kind: .document), SearchAttachment(name: "Launch-checklist.pdf", kind: .document),
                    SearchAttachment(name: "Pricing-summary.png", kind: .visual),
                ], edited: true),
            SearchStandInMessage(event: try event(), room: sales, sender: jonah, sent: at(5, 10, 3), text: "Can we quote the old prices to Fabrikam until the end of the quarter?"),
            SearchStandInMessage(
                event: try event(), room: product, sender: priya, sent: at(5, 10, 21), text: "Only for renewals signed before launch day. New quotes use the new price list.",
                thread: .thread(root: rollout)),
            SearchStandInMessage(event: try event(), room: design, sender: theo, sent: at(4, 16, 45), text: "The pricing page hero is ready for review: three tiers, annual toggle on by default."),
            SearchStandInMessage(
                event: try event(), room: product, sender: maya, sent: at(4, 17, 2), text: "Let's research how competitors show annual pricing before we lock it.",
                thread: .thread(root: rollout)),
            SearchStandInMessage(event: try event(), room: direct, sender: daniel, sent: at(2, 9, 30), text: "@Ava do you have the final pricing deck? Finance wants it by Friday.", mentions: [ava], direct: true),
            SearchStandInMessage(
                event: try event(), room: direct, sender: ava, sent: at(2, 9, 41), text: "Sent it this morning, Pricing-deck-v7.key in the launch folder.",
                files: [SearchAttachment(name: "Pricing-deck-v7.key", kind: .document)], direct: true),
            SearchStandInMessage(event: try event(), room: product, sender: jonah, sent: at(1, 11, 15), text: "Support macros for the price change are live. https://help.example.org/macros", pinned: true),
            SearchStandInMessage(event: try event(), room: launch, sender: theo, sent: at(1, 12, 10), text: "The lanch party moved to Friday at four."),
            SearchStandInMessage(event: try event(), room: sales, sender: jonah, sent: at(7, 9, 0), text: "Rolout pricnig checklist attached, typos and all."),
            SearchStandInMessage(event: try event(), room: sales, sender: priya, sent: at(7, 9, 30), text: "The pricing rollout email went out to every account manager."),
            SearchStandInMessage(event: try event(), room: launch, sender: sara, sent: at(3, 16, 0), text: "Pricing rollout retro notes are in the doc."),
            SearchStandInMessage(event: try event(), room: launch, sender: sara, sent: at(1, 13, 0), text: "Launch retro on Thursday. Bring one thing that went well and one we should change."),
            SearchStandInMessage(event: try event(), room: launch, sender: priya, sent: at(0, 9, 12), text: "Pricing went live in all regions. Dashboards look healthy so far.", mentions: [ava]),
            SearchStandInMessage(event: try event(), room: product, sender: theo, sent: at(0, 10, 5), text: "Résumé of the pricing feedback so far: customers like the annual toggle."),
            SearchStandInMessage(event: try event(), room: sales, sender: daniel, sent: at(11, 8, 50), text: "Quarterly targets are in the sheet, nothing about pricing yet."),
            SearchStandInMessage(event: try event(), room: design, sender: ava, sent: at(10, 12, 0), text: "Glass toolbar mockups attached for the composer review.", files: [SearchAttachment(name: "Composer-glass.png", kind: .visual)]),
        ]
        return SearchStandInCorpus(
            me: ava, people: people, rooms: rooms, messages: messages, corrections: ["pricng": "pricing", "lanch": "launch", "rolout": "rollout", "pricnig": "pricing", "jonha": "jonah"], calendar: calendar)
    }
}
