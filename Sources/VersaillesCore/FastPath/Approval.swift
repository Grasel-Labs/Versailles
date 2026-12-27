import Foundation

/// What is said of something that was just done and is right as it is: "tá bom", "isso aí", "agora sim", "that's good". With what is only polite
/// (`Courtesy`), it asks for nothing: what was done stays.
enum Approval {
    /// How many of the first `words` only approve or are polite, up to the end of them or to another order. 0 when they go on in some other way:
    /// "isso é do Spotify", "tá bom não". `ofTheVolume`: "chega" and "deixa quieto" too, which after anything else may stop it or take it back.
    static func length(of words: [String], ofTheVolume: Bool = false) -> Int {
        var length = 0
        while length < words.count {
            let left = words[length...]
            guard let next = (1...left.count).last(where: { Courtesy.isAll(left.prefix($0)) || approves(left.prefix($0), ofTheVolume) }) else { break }
            length += next
        }
        guard length > 0 else { return 0 }
        // "Isso é do Spotify" is written here with the "e" of "tá bom e abre o Notas".
        let rest = words[length...].drop(while: LiveSpeechSegmenter.connectors.contains)
        return rest.isEmpty ? words.count : StopPhrases.opensWithAnOrder(Array(rest)) ? length : 0
    }

    private static func approves(_ words: ArraySlice<String>, _ ofTheVolume: Bool) -> Bool {
        let said = ofTheVolume ? good.union(enough) : good
        guard let last = words.last, !LiveSpeechSegmenter.connectors.contains(last), words.allSatisfy({ said.contains($0) || company.contains($0) }) else { return false }
        return words.contains(where: said.contains) || ["that", "thats"].contains(words.first) && last == "it" || words.elementsEqual(["muito", "bem"])
    }

    private static let good: Set<String> = [
        "bom", "boa", "melhor", "otimo", "otima", "perfeito", "perfeita", "beleza", "blz", "pronto", "isso", "assim", "ok", "okay", "certo", "certinho", "sim", "legal", "show", "maravilha", "melhorou", "joia",
        "good", "great", "perfect", "fine", "nice", "yes", "yeah", "yep", "cool", "better",
    ]
    private static let enough: Set<String> = ["chega", "basta", "deixa", "deixe", "quieto", "enough", "leave"]
    private static let company: Set<String> = [
        "ta", "esta", "ficou", "bem", "it", "and", "agora", "ai", "ja", "mesmo", "muito", "so", "e", "que", "aqui", "s", "that", "thats", "is", "now", "there", "all", "right", "like", "this", "much", "very", "just",
    ]
}
