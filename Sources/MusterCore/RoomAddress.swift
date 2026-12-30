import Foundation

/// Who a person's words in a room are for, read from the words alone (ADR 0005). It runs on this Mac
/// before anyone answers, so it costs no model call; when it cannot tell, it says so and the room
/// goes on with whoever was speaking.
enum RoomAddress: Equatable {
    /// "everyone", "guys", "¿qué opináis?".
    case everyone
    /// "todos menos CMO".
    case everyoneBut([UUID])
    /// "el resto, ¿cómo lo veis?", "what about the others?": whoever has not answered yet.
    case theRest
    /// "CTO, ¿puedes mirarlo?", "y tú CAIO?".
    case named([UUID])
    case unclear

    static func read(_ text: String, among members: [Agent]) -> RoomAddress {
        // Quoted words and code are what the message is about, not who it talks to.
        let words = plain(strippingQuotes(text))
        guard !words.isEmpty else { return .unclear }
        let left = excluded(in: words, members: members)
        if !left.isEmpty { return .everyoneBut(left) }
        if callsTheRest(words) { return .theRest }
        if matches(words, everyonePhrases) { return .everyone }
        let named = called(in: words, members: members)
        if !named.isEmpty { return .named(named) }
        if matches(words, groupPhrases) || speaksToSeveral(text: strippingQuotes(text)) { return .everyone }
        return .unclear
    }

    /// "?", "hola?", "¿seguís ahí?": no request of its own, only a call for the answer that is missing.
    static func isNudge(_ text: String) -> Bool {
        let words = plain(text)
        return matches(words, [
            #"^[?!.\s]*\?[?!.\s]*$"#,
            #"^(hola+|holi|hello+|hey+|eh+|oye|alo|y(\s+(bien|entonces|que))?|entonces|nada|nadie|so|well|anyone|anybody)\s*[?!.]*\?[?!.\s]*$"#,
            #"^(hola\s*,?\s*)?(sigues|seguis|estas|estais|hay\s+alguien|are\s+you|is\s+anyone|anyone|anybody)\s+(ahi|there|alive)\s*[?!.]*$"#,
        ])
    }

    // MARK: Phrases, without accents and in lower case

    private static let everyonePhrases = [
        #"\bentre\s+tod[oa]s\b"#,
        #"\btod[oa]\s+(el|la)\s+(equipo|sala)\b"#,
        #"\btod[oa]s\s+(junt[oa]s|vosotr[oa]s|ustedes)\b"#,
        #"\bcada\s+un[oa]\s+(de\s+vosotr[oa]s|de\s+ustedes|que|desde)\b"#,
        #"(^|[.!?]\s*)(y\s+|a\s+ver\s+)?tod[oa]s\s*[,:]"#,
        #"\b(all\s+of\s+you|you\s+all|y'all|each\s+of\s+you|everyone|everybody|the\s+whole\s+team)\b"#,
    ]

    private static let groupPhrases = [
        // "pongámonos manos a la obra guys", but not "ask the guys at the bank".
        #"(?<!\b(the|los|las|mis|sus|my|those|these|unos|esos|estos)\s)\b(guys|folks|chicos|chicas|muchachos)\s*([,:.!?]|$)"#,
        #"(^|[.!?]\s*)((hola|buenas|hey|hi|hello|oye|oid|vale|ok|gracias|thanks)[,\s]+)?(equipo|team|gente|crew|guys|folks|chicos|chicas|muchachos)\b\s*[,:.!?]"#,
        #",\s*(equipo|team|gente|crew)\s*[.!?]*$"#,
    ]

    /// Said as the subject ("el resto cómo lo veis"), never as a thing ("arregla el resto", "the
    /// rest of the files", "el resto está bien").
    private static let rest = #"(el\s+resto|l[oa]s\s+demas|l[oa]s\s+otr[oa]s|the\s+rest|the\s+others)(\s+(de\s+vosotr[oa]s|de\s+ustedes|del\s+equipo|de\s+la\s+sala|of\s+you|of\s+the\s+team))?\b(?!\s+(de|del|of|esta|estan|queda|quedan|va|van|es|son|is|are|looks|look|seems)\b)"#

    private static func callsTheRest(_ words: String) -> Bool {
        if matches(words, [
            #"\b(everyone|everybody|anyone|anybody)\s+else\b"#,
            #"\b(alguien|algun[oa])\s+mas\s*([,?]|$|opina|tiene|quiere|lo\s+ve|se\s+apunta)"#,
            #"\bthe\s+rest\s+of\s+you\b"#,
            #"\b(resto|demas|otr[oa]s)\s+de\s+(vosotr[oa]s|ustedes)\b"#,
            #"\b(pregunta|preguntad|preguntale|ask)\s+(al\s+resto|a\s+l[oa]s\s+(demas|otr[oa]s)|the\s+(rest|others))\s*([,:.?!]|$)"#,
        ]) { return true }
        let opens = #"(?:^|[.,;:!?\n]\s*|\b(?:y|and|pero|but|ahora|entonces|vale|ok|so|now|que\s+(?:tal|opinan?|piensan?|dicen?|opinais|pensais|decis)|(?:what|how)\s+about|what\s+do)\s+)"#
        guard matches(words, [opens + rest]) else { return false }
        return words.contains("?") || words.split(separator: " ").count <= 4
            || matches(words, [#"\b(que|como|quien|how|what|think|opin\w+|ve[ai]s|deci[ds]|responded|contestad)\b"#])
    }

    private static func excluded(in words: String, members: [Agent]) -> [UUID] {
        guard let cut = words.range(
            of: #"\b(tod[oa]s|everyone|everybody|all\s+of\s+you|tod[oa]\s+el\s+equipo)\b.{0,24}?\b(menos|excepto|salvo|except|but)\s+"#,
            options: .regularExpression
        ) else { return [] }
        return run(of: names(members), at: String(words[cut.upperBound...])).ids
    }

    // MARK: Names said without an @

    /// Names the message opens or closes with, as when calling someone: "CTO, mira esto", "y tú
    /// CMO?", "what do you think, Fleet?". A name inside a sentence is someone being talked about.
    private static func called(in words: String, members: [Agent]) -> [UUID] {
        let names = names(members)
        var start = words
        while let lead = start.range(of: #"^(y|e|and|pero|but|oye|hey|hola|hi|ok|okay|vale|venga|a\s+ver|tu|you|gracias|thanks)\b[\s,]*"#, options: .regularExpression) {
            start.removeSubrange(lead)
        }
        let opening = run(of: names, at: start)
        if !opening.ids.isEmpty, matches(opening.after, [
            #"^\s*([,:?!.]|$)"#,
            #"^\s+(tu|vosotr[oa]s|you|que|como|cual|cuando|donde|puedes|podeis|podrias|mira|mirad|haz|haced|dime|decid|revisa|revisad|opina|explica|what|how|can|could|would|do|please|check|look|tell)\b"#,
        ]) { return opening.ids }
        guard let tail = words.range(of: #"(,\s*|\b(y\s+)?(tu|and\s+you)\s+)([^,.!?]+)[.!?\s]*$"#, options: .regularExpression) else { return [] }
        let closing = String(words[tail]).replacingOccurrences(of: #"^(,\s*)?((y\s+)?tu\s+|and\s+you\s+)?"#, with: "", options: .regularExpression)
        let last = run(of: names, at: closing)
        return matches(last.after, [#"^[\s.!?]*$"#]) ? last.ids : []
    }

    private static func names(_ members: [Agent]) -> [(name: String, id: UUID)] {
        members.map { (plain($0.name), $0.id) }.filter { !$0.name.isEmpty }.sorted { $0.name.count > $1.name.count }
    }

    /// The names in a row at the start of `text` ("CTO, CAIO y VP of Growth"), and what follows them.
    private static func run(of names: [(name: String, id: UUID)], at text: String) -> (ids: [UUID], after: String) {
        var ids: [UUID] = []
        var rest = text
        while true {
            let next = ids.isEmpty ? rest : rest.replacingOccurrences(of: #"^\s*(,|y|e|and|&)\s*(y\s+|and\s+)?"#, with: "", options: .regularExpression)
            guard let hit = names.first(where: { entry in
                guard !ids.contains(entry.id) else { return false }
                return next.range(of: "^@?" + NSRegularExpression.escapedPattern(for: entry.name) + #"(?!\w)"#, options: .regularExpression) != nil
            }), let end = next.range(of: hit.name)?.upperBound else { return (ids, rest) }
            ids.append(hit.id)
            rest = String(next[end...])
        }
    }

    // MARK: Verbs

    private static let notVerbs: Set<String> = [
        "seis", "dieciséis", "veintiséis", "dieciseis", "veintiseis", "país", "pais", "beis", "jamais", "calais", "relais", "palais", "jerséis",
    ]
    private static let severalWords: Set<String> = [
        "vosotros", "vosotras", "ustedes", "os", "sois", "decís", "venís", "seguís", "decidme", "decidnos", "contadme", "haced", "hacedlo",
        "mirad", "miradlo", "revisad", "revisadlo", "poneos", "seguid", "responded", "contestad", "opinad", "pensad",
    ]

    /// Spanish says "you all" in the verb: "¿cómo lo veis?", "¿qué opináis?". Only in a short message:
    /// in a long one those verbs are likely part of something pasted.
    private static func speaksToSeveral(text: String) -> Bool {
        guard text.count <= 280 else { return false }
        let tokens = text.lowercased().components(separatedBy: CharacterSet.letters.inverted)
        if tokens.contains(where: { word in
            severalWords.contains(word) || (!notVerbs.contains(word) && word.count >= 4
                && ["áis", "éis", "ais", "eis"].contains { word.hasSuffix($0) })
        }) { return true }
        return matches(plain(text), [#"\bque\s+(opinan|piensan|creen|dicen)\s*\?*$"#])
    }

    // MARK: Text

    private static func matches(_ text: String, _ patterns: [String]) -> Bool {
        patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    private static func plain(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "¿", with: "").replacingOccurrences(of: "¡", with: "")
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func strippingQuotes(_ text: String) -> String {
        [#"(?s)```.*?(```|$)"#, #"`[^`\n]*`"#, #"«[^»]*»"#, #"“[^”]*”"#, #""[^"\n]*""#].reduce(text) {
            $0.replacingOccurrences(of: $1, with: " ", options: .regularExpression)
        }
    }
}
