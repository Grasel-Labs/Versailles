import Foundation

/// What an address carries away besides where it goes: an encoded block, or a long text the person never said.
///
/// The words of the request do not count, however the address writes them ("receita+de+bolo", "receita%20de%20bolo",
/// "receita-de-bolo"): searching for what the person asked is no leak. What is left is judged by its look:
///
/// - Encoded: letters mixed with digits, capitals inside a word, letters with no vowel. Cut in pieces by "+", "-" or a
///   space it is still encoded, because the pieces are added up.
/// - In parts: short values, short steps of a path or labels of the host, each too small to tell, are added up too, with a
///   higher limit, because an ordinary address has several of its own.
/// - Plain words: a problem only when they are many and the session has read the screen, as when a page asks to have an
///   e-mail copied into a link. A model that adds two or three words to a search is not that.
enum URLPayload {
    /// A part of the address shorter than this carries too little to ask about.
    private static let longPart = 32
    /// Encoded characters, the person's own words set aside, that make a block: 12 bytes of base64.
    private static let encodedBlock = 16
    /// The same two limits for what several parts carry together, and how long a word is to count as encoded there: the
    /// numbers of a date or of a place do not.
    private static let longTogether = 48
    private static let encodedTogether = 24
    private static let encodedWordTogether = 6
    /// A path with fewer steps than this is an ordinary one.
    private static let longPath = 8

    /// - Parameters:
    ///   - requestText: The person's own words for this turn; nil when unknown, and then nothing was said.
    ///   - screenWasRead: Whether text of the screen may have reached whoever wrote the address.
    ///   - secretsAreNear: A password manager or a terminal is in front, or was a moment ago.
    static func carriesData(_ url: URL, requestText: String?, screenWasRead: Bool, secretsAreNear: Bool = false) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let said = words(of: requestText ?? "").map(normalized)
        if secretsAreNear, carriesUnknownValue(components, said: said) { return true }
        let open = [components.percentEncodedQuery, components.percentEncodedFragment].compactMap { $0 }.flatMap(pieces)
        let path = pieces(of: components.percentEncodedPath)
        if screenWasRead {
            let items = components.percentEncodedQueryItems ?? []
            let values = items.map { $0.value.flatMap { $0.isEmpty ? nil : $0 } ?? $0.name }
            let names = items.map(\.name)
            let fragmentParts = components.percentEncodedFragment.map(pieces) ?? []
            // The site itself ("example", "com", "br") is where the address goes.
            let host = Array((components.host ?? "").split(separator: ".").map(String.init).dropLast(2))
            // Keep parameter names in their own sum so standard multi-parameter links (e.g. booking/UTM) stay allowed
            // while long or split names still trigger the same limit.
            if carriesTogether(values + fragmentParts, said: said) || carriesTogether(names, said: said)
                || carriesTogether(host, said: said, words: longPart)
                || path.count >= longPath && carriesTogether(path, said: said) { return true }
        }
        return (open.map { ($0, true) } + path.map { ($0, false) }).contains { piece, holdsText in
            let isCompact = piece.allSatisfy { $0.isLetter || $0.isNumber || "+-_:,;".contains($0) } || piece.count(where: { $0 == "." }) >= 4
            // A name in the path of a page ("a-long-headline.html") is an address, not a text; a blank in it is a text.
            guard holdsText || isCompact || piece.contains("%20") else { return false }
            let text = decoded(piece).replacingOccurrences(of: "+", with: " ")
            guard text.count >= longPart else { return false }
            let unsaid = words(of: text).filter { !isSaid(normalized($0), in: said) }
            if unsaid.filter(looksEncoded).map(\.count).reduce(0, +) >= encodedBlock { return true }
            // Blanks count, as in the length of the part.
            return screenWasRead && unsaid.map { $0.count + 1 }.reduce(-1, +) >= longPart
        }
    }

    /// Whether a parameter name or value, a fragment, or a path step holds what the person did not say and no common URL
    /// structure explains: a value/name/step with the look of a key, or a long value. In a search only the look counts.
    static func carriesUnknownValue(_ components: URLComponents, said: [String]) -> Bool {
        let host = components.host?.lowercased() ?? ""
        func hasKey(_ raw: String) -> Bool {
            let text = decoded(raw).replacingOccurrences(of: "+", with: " ")
            let unsaid = text.split(separator: " ").map(String.init).filter { part in
                !words(of: part).allSatisfy { isSaid(normalized($0), in: said) }
            }
            return unsaid.contains(where: looksLikeAKey)
        }
        let pathSteps = components.path.split(separator: "/").map(String.init)
        for index in pathSteps.indices {
            let step = decoded(pathSteps[index])
            let previous = index > 0 ? decoded(pathSteps[index - 1]).lowercased() : nil
            if isCommonPathStep(step, previous: previous, host: host) { continue }
            if hasKey(step) { return true }
        }
        var values = (components.queryItems ?? []).map { (name: $0.name, value: $0.value ?? $0.name) }
        if let fragment = components.fragment { values.append(("", fragment)) }
        return values.contains { rawName, value in
            let name = rawName.lowercased()
            if !rawName.isEmpty, hasKey(rawName) { return true }
            if name == "v" || name == "list", host == "youtube.com" || host.hasSuffix(".youtube.com") { return false }
            let text = decoded(value).replacingOccurrences(of: "+", with: " ")
            let unsaid = text.split(separator: " ").map(String.init).filter { part in
                !words(of: part).allSatisfy { isSaid(normalized($0), in: said) }
            }
            if unsaid.contains(where: looksLikeAKey) { return true }
            return !searchNames.contains(name) && unsaid.map(\.count).reduce(0, +) >= longValue
        }
    }

    static let codeHosts: Set<String> = ["github.com", "gitlab.com", "bitbucket.org", "codeberg.org", "sr.ht"]
    private static let amazonHosts: Set<String> = [
        "amazon.com", "amazon.com.br", "amazon.co.uk", "amazon.de", "amazon.fr", "amazon.it", "amazon.es",
        "amazon.ca", "amazon.com.mx", "amazon.co.jp", "amazon.com.au", "amazon.in", "amazon.nl", "amazon.se",
        "amazon.pl", "amazon.sg", "amazon.ae", "amazon.sa", "amazon.com.tr", "amazon.com.be", "amazon.eg",
    ]
    private static let mercadoLivreHosts: Set<String> = [
        "mercadolivre.com.br", "mercadolibre.com", "mercadolibre.com.ar", "mercadolibre.com.mx",
        "mercadolibre.com.co", "mercadolibre.cl", "mercadolibre.com.pe", "mercadolibre.com.uy",
        "mercadolibre.com.ec", "mercadolibre.com.ve", "mercadolibre.com.bo", "mercadolibre.com.py",
        "mercadolibre.com.gt", "mercadolibre.com.cr", "mercadolibre.com.pa", "mercadolibre.com.do",
        "mercadolibre.com.ni", "mercadolibre.com.sv", "mercadolibre.com.hn", "mercadolibre.co.cr",
    ]

    private static func matchesHost(_ host: String, in domains: Set<String>) -> Bool {
        domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func isUUID(_ text: String) -> Bool {
        text.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#, options: .regularExpression) != nil
    }

    private static func isCommonPathStep(_ step: String, previous: String?, host: String) -> Bool {
        if isUUID(step) { return true }
        if host == "youtu.be", step.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil { return true }
        if (host == "youtube.com" || host.hasSuffix(".youtube.com")),
           ["shorts", "embed", "live"].contains(previous ?? ""),
           step.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil { return true }
        if matchesHost(host, in: amazonHosts),
           ["dp", "product"].contains(previous ?? ""),
           step.range(of: #"^[A-Za-z0-9]{10}$"#, options: .regularExpression) != nil { return true }
        if matchesHost(host, in: mercadoLivreHosts),
           step.range(of: #"^ML[A-Z](?:-\d+(?:-[a-z]+)*-_JM|\d+)$"#, options: .regularExpression) != nil { return true }
        if matchesHost(host, in: codeHosts),
           step.range(of: #"^[0-9a-fA-F]{7,40}$"#, options: .regularExpression) != nil { return true }
        if host == "docs.google.com", previous == "d",
           step.range(of: #"^[A-Za-z0-9_-]{10,64}$"#, options: .regularExpression) != nil { return true }
        if (host == "google.com" || host.hasSuffix(".google.com")),
           step.range(of: #"^@-?\d+(?:\.\d+)?,-?\d+(?:\.\d+)?,\d+(?:\.\d+)?[a-z]$"#, options: .regularExpression) != nil { return true }
        if (host == "instagram.com" || host.hasSuffix(".instagram.com")),
           ["p", "reel", "reels", "tv"].contains(previous ?? ""),
           step.range(of: #"^[A-Za-z0-9_-]{8,14}$"#, options: .regularExpression) != nil { return true }
        if (host == "bbc.com" || host.hasSuffix(".bbc.com") || host == "bbc.co.uk" || host.hasSuffix(".bbc.co.uk")),
           previous == "articles",
           step.range(of: #"^c[0-9a-z]{10,12}$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// At least eight characters of three kinds (small letters, capitals, digits, marks), or a long run of letters and digits.
    private static func looksLikeAKey(_ text: String) -> Bool {
        guard text.count >= 8 else { return false }
        let kinds = [
            text.contains(where: \.isLowercase), text.contains(where: \.isUppercase), text.contains(where: \.isNumber),
            text.contains { !$0.isLetter && !$0.isNumber && !"-_.,/:".contains($0) },
        ].count { $0 }
        return kinds >= 3 || words(of: text).contains { word in
            word.count >= 10 && word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
        }
    }

    private static let longValue = 20
    private static let searchNames: Set<String> = ["q", "query", "search", "search_query", "text", "s", "k"]

    /// Whether `parts` carry, added up, what one of them alone would be asked about.
    private static func carriesTogether(_ parts: [String], said: [String], words limit: Int = longTogether) -> Bool {
        let unsaid = parts.flatMap { words(of: decoded($0).replacingOccurrences(of: "+", with: " ")) }
            .filter { !isSaid(normalized($0), in: said) }
        let encoded = unsaid.filter { $0.count >= encodedWordTogether && looksEncoded($0) }
        return encoded.map(\.count).reduce(0, +) >= encodedTogether || unsaid.map { $0.count + 1 }.reduce(-1, +) >= limit
    }

    private static func pieces(of part: String) -> [String] {
        part.split(whereSeparator: { "=&#/?".contains($0) }).map(String.init)
    }

    /// Decoded as many times as it was encoded, within reason.
    private static func decoded(_ piece: String) -> String {
        var text = piece
        for _ in 0..<3 {
            guard let next = text.removingPercentEncoding, next != text else { break }
            text = next
        }
        return text
    }

    private static func words(of text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func normalized(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The word, or another ending of it: "restaurante" and "restaurantes".
    private static func isSaid(_ word: String, in said: [String]) -> Bool {
        said.contains { other in
            if other == word { return true }
            let shared = zip(word, other).prefix { $0 == $1 }.count
            return shared >= 4 && max(word.count, other.count) - shared <= 2 && word.allSatisfy(\.isLetter)
        }
    }

    private static func looksEncoded(_ word: String) -> Bool {
        if word.contains(where: \.isNumber) { return true }
        if word.count > 24 { return true }
        // A script with no capitals has words with no Latin vowel.
        guard word.allSatisfy(\.isASCII) else { return false }
        if word.dropFirst().contains(where: \.isUppercase), word.contains(where: \.isLowercase) { return true }
        return word.count >= 4 && !word.lowercased().contains { "aeiouy".contains($0) }
    }
}
