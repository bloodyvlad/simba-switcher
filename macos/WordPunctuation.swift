/// Punctuation outside a single spelling. Symbols inside a word are still
/// available as physical letter keys (for example the semicolon in ma;ana).
struct WordPunctuation {
    let leading: Substring
    let core: Substring
    let trailing: Substring

    private static let opening = Set("¿¡!?«‹“‘„‚\"'([{")
    private static let closing = Set(".,;:!?…»›”’\"')]}")

    init(_ text: String) {
        let leading = text.prefix { Self.opening.contains($0) }
        let rest = text[leading.endIndex...]
        var end = rest.endIndex
        while end != rest.startIndex {
            let previous = rest.index(before: end)
            guard Self.closing.contains(rest[previous]) else { break }
            end = previous
        }
        self.leading = leading
        self.core = rest[..<end]
        self.trailing = rest[end...]
    }

    var hasEdges: Bool { !leading.isEmpty || !trailing.isEmpty }

    struct EdgeReading {
        let punctuation: String
        let adjoining: String
    }

    /// In outside-to-inside order, a mapped symbol is punctuation. A mapped
    /// letter may complete the spelling ("rke," → "клуб"). To recover a
    /// literal delimiter after a failed reading, move it outside the spelling.
    /// Every neighboring symbol keeps its own physical mapping.
    private func readings(_ edge: Substring, leading: Bool, map: (Character) -> Character?) -> [EdgeReading] {
        let original = leading ? Array(edge) : Array(edge.reversed())
        let mapped = original.map { map($0) ?? $0 }
        func inTextOrder(_ characters: ArraySlice<Character>) -> String {
            leading ? String(characters) : String(characters.reversed())
        }
        var readings: [EdgeReading] = []
        var punctuation: [Character] = []
        for (index, ch) in mapped.enumerated() {
            // A connector such as Spanish-ISO "_" forms part of an identifier.
            // It cannot close a question just because US "?" occupies its key.
            if (ch.isPunctuation || ch.isSymbol) && ch.unicodeScalars.first?.properties.generalCategory != .connectorPunctuation {
                punctuation.append(ch)
            } else {
                readings.append(EdgeReading(punctuation: inTextOrder(punctuation[...]),
                                            adjoining: inTextOrder(mapped[index...])))
                punctuation.append(original[index])
            }
        }
        readings.append(EdgeReading(punctuation: inTextOrder(punctuation[...]), adjoining: ""))
        return readings
    }

    func edgeReadings(map: (Character) -> Character?) -> (leading: [EdgeReading], trailing: [EdgeReading]) {
        (readings(leading, leading: true, map: map), readings(trailing, leading: false, map: map))
    }
}
