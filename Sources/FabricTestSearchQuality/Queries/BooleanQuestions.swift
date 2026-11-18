/// `OR` and how clauses combine (spec Q1, Q5, Q8), after every earlier question so their ids stay. Each question has
/// words of its own, and its grades are written by hand: the right result is a set.
enum BooleanQuestions {
    /// Every such question.
    static func all() -> [QueryDraft] {
        var drafts: [QueryDraft] = []
        var index = 0
        /// A question of `kind` typed `text`, its messages (text, in the set or not, from, in).
        func add(_ kind: QueryClass, _ text: String, words: [String], _ messages: [(String, Bool, String, String)]) {
            drafts.append(
                QueryDraft(kind, text, words: words, anchors: words.filter { $0 != "or" && $0 != "plan" }, messages.enumerated().map { offset, message in
                    PlantedMessage(message.3, message.2, age: 5 + index * 3 + offset, minute: 600, message.0.replacing(" [file]", with: ""),
                        message.1 ? .answer : .outsideQuery, files: message.0.contains("[file]") ? ["notes.pdf"] : [])
                }))
            index += 1
        }
        let general = "general"
        add(.orQuery, "albatross OR bluejay", words: ["albatross", "bluejay"], [
            ("albatross launch is on", true, "praman", general), ("bluejay launch is on", true, "tortega", general),
            ("albatross and bluejay launch together", true, "gokafor", general), ("the chickadee launch is on", false, "lweber", general),
        ])
        add(.orQuery, "dunnock OR firecrest goldcrest", words: ["dunnock", "firecrest", "goldcrest"], [
            ("dunnock review with goldcrest", true, "praman", general), ("firecrest review with goldcrest", true, "tortega", general),
            ("dunnock review alone", false, "gokafor", general), ("firecrest review alone", false, "lweber", general),
            ("goldcrest review alone", false, "cmartin", general),
        ])
        add(.orQuery, "goldfinch hawfinch OR jacana", words: ["goldfinch", "hawfinch", "jacana"], [
            ("goldfinch notes mention hawfinch", true, "praman", general), ("goldfinch notes mention jacana", true, "tortega", general),
            ("goldfinch notes only", false, "gokafor", general), ("hawfinch and jacana notes", false, "lweber", general),
        ])
        add(.orQuery, "kookaburra OR lorikeet OR mockingbird", words: ["kookaburra", "lorikeet", "mockingbird"], [
            ("kookaburra demo friday", true, "praman", general), ("lorikeet demo friday", true, "tortega", general),
            ("mockingbird demo friday", true, "gokafor", general), ("the nuthatch demo friday", false, "lweber", general),
        ])
        add(.orQuery, "\"ovenbird plan\" OR phalarope", words: ["ovenbird", "plan", "phalarope"], [
            ("the ovenbird plan is cleared by finance", true, "praman", general), ("phalarope is cleared by finance", true, "tortega", general),
            ("plan for the ovenbird is still open", false, "gokafor", general),
        ])
        add(.orQuery, "rosella or sapsucker", words: ["rosella", "or", "sapsucker"], [
            ("rosella or sapsucker, pick one", true, "praman", general), ("rosella and sapsucker both", false, "tortega", general),
            ("rosella alone", false, "gokafor", general),
        ])
        add(.orQuery, "treecreeper from:@praman from:@tortega", words: ["treecreeper"], [
            ("treecreeper budget from finance", true, "praman", general), ("treecreeper budget again", true, "tortega", general),
            ("treecreeper budget third copy", false, "gokafor", general),
        ])
        add(.orQuery, "wagtail in:#engineering in:#design", words: ["wagtail"], [
            ("wagtail rollout plan", true, "praman", "engineering"), ("wagtail rollout mockups", true, "tortega", "design"),
            ("wagtail rollout in sales", false, "gokafor", "sales"),
        ])
        add(.orQuery, "whimbrel has:link has:file", words: ["whimbrel"], [
            ("whimbrel spec https://docs.example.com/whimbrel [file]", true, "praman", general),
            ("whimbrel spec https://docs.example.com/whimbrel-old", false, "tortega", general),
            ("whimbrel spec attached [file]", false, "gokafor", general),
        ])
        add(.orQuery, "bunting bunting", words: ["bunting"], [
            ("bunting order is in", true, "praman", general), ("the crossbill order is in", false, "tortega", general),
        ])
        return drafts
    }
}
