struct Counts {
    let highlights: HintField<Int64>
    let name: HintField<String>

    init(json: JSONView) {
        highlights = HintField.readCount("highlight_count", of: json)
        name = HintField.read("name", of: json)
    }
}
