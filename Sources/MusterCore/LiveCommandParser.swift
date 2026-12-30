import Foundation

/// Deterministic, bounded Spanish/English command parser for Muster Live (Spec 0005, ADR 0060).
/// Classifies immediate local interrupts (`para`/`stop`), session close (`deja de escuchar`/
/// `cierra live`), mute, verified local app switching (`abre Safari`, `vuelve a TextEdit`), and
/// complex teammate instructions or mid-task corrections. Rejects negations, quotes, URLs, file
/// paths, shell syntax, incomplete fragments and compound task clauses from the local launch lane.

public enum LiveParsedCommand: Equatable, Sendable {
    case stopTask
    case closeLive
    case muteMic
    case openOrFocusApp(query: String, isSwitch: Bool)
    case openURL(urlString: String, browserQuery: String?)
    case teammateInstruction(text: String, isCorrection: Bool)
    case ignored
}

/// Safe subset of commands that may be acted on from a stable partial transcript without waiting
/// for end-of-utterance pause (never irreversible actions or app launches).
public enum LivePartialHint: Equatable, Sendable {
    case none
    case stopTask
    case closeLive
}

public enum LiveCommandParser {
    /// Checks only safe local interrupt/close commands on a partial transcript.
    /// Never triggers an app launch or irreversible action from unstable partial text.
    public static func parsePartial(_ raw: String) -> LivePartialHint {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsQuotesOrReportedSpeech(trimmed) else { return .none }
        let norm = normalize(trimmed)
        if isNegatedControl(norm) { return .none }
        if closePhrases.contains(norm) { return .closeLive }
        if stopPhrases.contains(norm) { return .stopTask }
        return .none
    }

    /// Parses a finalized spoken utterance deterministically.
    public static func parseFinal(_ raw: String, hasActiveTask: Bool = false) -> LiveParsedCommand {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .ignored }

        let norm = normalize(trimmed)
        guard !norm.isEmpty else { return .ignored }

        // Quotes or reported speech are never interpreted as local control or app-launch commands.
        let hasQuotes = containsQuotesOrReportedSpeech(trimmed)
        if !hasQuotes && !isNegatedControl(norm) {
            if closePhrases.contains(norm) { return .closeLive }
            if stopPhrases.contains(norm) { return .stopTask }
            if mutePhrases.contains(norm) { return .muteMic }
        }

        // Local app open / focus / switch or explicit safe public https:// URL open
        // (strictly bounded; rejects negations, quotes, file paths, shell syntax, incomplete fragments).
        if !hasQuotes {
            if isIncompleteLaunchFragment(raw: trimmed, normalized: norm) {
                return .ignored
            }
            if let urlCmd = parseLocalURLCommand(raw: trimmed, normalized: norm) {
                return urlCmd
            }
            if let appCmd = parseLocalAppCommand(raw: trimmed, normalized: norm) {
                return appCmd
            }
        }

        let isCorrection = hasActiveTask && looksLikeCorrection(norm)
        return .teammateInstruction(text: trimmed, isCorrection: isCorrection)
    }

    // MARK: Normalization

    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == " " {
                return Character(scalar)
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    // MARK: Local control phrase sets (Spanish + English)

    private static let stopPhrases: Set<String> = [
        "para", "parate", "detente", "deten", "detener", "cancela", "cancelar",
        "para eso", "para la tarea", "para ya", "espera para", "basta",
        "stop", "stop it", "stop task", "stop that", "cancel", "cancel task", "cancel that", "halt",
    ]

    private static let closePhrases: Set<String> = [
        "deja de escuchar", "dejar de escuchar", "cierra live", "cerrar live",
        "apaga live", "apagar live", "sal de live", "salir de live", "termina live", "terminar live",
        "desactiva live", "cierra modo live",
        "stop listening", "close live", "turn off live", "exit live", "end live", "quit live", "disable live",
    ]

    private static let mutePhrases: Set<String> = [
        "silencia", "silenciar", "silencia el micro", "silencia el microfono", "pausa el micro",
        "mute", "mute mic", "mute microphone",
    ]

    private static let spokenApprovalPhrases: Set<String> = [
        "si", "yes", "ok", "okay", "vale", "dale", "claro", "adelante",
        "acepta", "aceptar", "aprueba", "aprobar", "permite", "permitir", "confirma", "confirmar",
        "allow", "approve", "accept", "confirm", "continue", "go ahead", "do it",
        "allow once", "permitir una vez", "si acepta", "si permite", "yes allow",
    ]

    /// True when `raw` looks like a bare verbal confirmation while an approval card is pending.
    /// Spoken text MUST NEVER approve an action card (Spec 0005 / ADR 0060).
    public static func isSpokenApprovalAttempt(_ raw: String) -> Bool {
        let norm = normalize(raw)
        return !norm.isEmpty && spokenApprovalPhrases.contains(norm)
    }

    // MARK: Local app launch/focus parsing & strict guards

    private struct LaunchPrefix {
        let words: [String]
        let isSwitch: Bool
    }

    /// Ordered longest-first so multi-word prefixes match before single-word verbs.
    private static let launchPrefixes: [LaunchPrefix] = [
        // Spanish switch / return
        LaunchPrefix(words: ["ahora", "vuelve", "a"], isSwitch: true),
        LaunchPrefix(words: ["vuelve", "a", "abrir"], isSwitch: true),
        LaunchPrefix(words: ["vuelve", "a"], isSwitch: true),
        LaunchPrefix(words: ["volver", "a"], isSwitch: true),
        LaunchPrefix(words: ["regresa", "a"], isSwitch: true),
        LaunchPrefix(words: ["cambia", "a"], isSwitch: true),
        LaunchPrefix(words: ["cambiar", "a"], isSwitch: true),
        LaunchPrefix(words: ["metete", "a"], isSwitch: true),
        LaunchPrefix(words: ["metete", "en"], isSwitch: true),
        LaunchPrefix(words: ["entra", "a"], isSwitch: true),
        LaunchPrefix(words: ["entra", "en"], isSwitch: true),
        LaunchPrefix(words: ["pasa", "a"], isSwitch: true),
        LaunchPrefix(words: ["ve", "a"], isSwitch: true),
        LaunchPrefix(words: ["ir", "a"], isSwitch: true),
        // Spanish open / focus
        LaunchPrefix(words: ["por", "favor", "abre"], isSwitch: false),
        LaunchPrefix(words: ["ahora", "abre"], isSwitch: false),
        LaunchPrefix(words: ["abre", "la", "aplicacion", "de"], isSwitch: false),
        LaunchPrefix(words: ["abre", "la", "app", "de"], isSwitch: false),
        LaunchPrefix(words: ["abre", "la", "aplicacion"], isSwitch: false),
        LaunchPrefix(words: ["abre", "la", "app"], isSwitch: false),
        LaunchPrefix(words: ["abre"], isSwitch: false),
        LaunchPrefix(words: ["abrir"], isSwitch: false),
        LaunchPrefix(words: ["enfoca"], isSwitch: false),
        LaunchPrefix(words: ["muestra"], isSwitch: false),
        LaunchPrefix(words: ["trae", "al", "frente"], isSwitch: true),
        // English switch / return
        LaunchPrefix(words: ["now", "switch", "to"], isSwitch: true),
        LaunchPrefix(words: ["go", "back", "to"], isSwitch: true),
        LaunchPrefix(words: ["switch", "back", "to"], isSwitch: true),
        LaunchPrefix(words: ["return", "to"], isSwitch: true),
        LaunchPrefix(words: ["back", "to"], isSwitch: true),
        LaunchPrefix(words: ["switch", "to"], isSwitch: true),
        // English open / focus
        LaunchPrefix(words: ["please", "open"], isSwitch: false),
        LaunchPrefix(words: ["now", "open"], isSwitch: false),
        LaunchPrefix(words: ["open", "the", "app"], isSwitch: false),
        LaunchPrefix(words: ["open", "app"], isSwitch: false),
        LaunchPrefix(words: ["open"], isSwitch: false),
        LaunchPrefix(words: ["launch"], isSwitch: false),
        LaunchPrefix(words: ["focus"], isSwitch: true),
        LaunchPrefix(words: ["show"], isSwitch: true),
    ]

    private static let negationLeadWords: Set<String> = [
        "no", "nunca", "jamas", "sin", "ni", "tampoco",
        "dont", "never", "without", "not",
    ]

    private static let trailingIncompleteWords: Set<String> = [
        "el", "la", "los", "las", "mi", "mis", "un", "una", "the", "my", "a", "an", "to",
        "y", "e", "o", "u", "pero", "que", "con", "en", "para", "por", "de", "del",
        "and", "or", "but", "with", "in", "on", "for", "of", "then",
        "app", "aplicacion",
    ]

    /// Clause connectors or action verbs that mean the utterance is a compound task, NOT a bare app launch.
    private static let compoundTaskTokens: Set<String> = [
        "y", "and", "then", "luego", "despues",
        "busca", "buscar", "search", "escribe", "escribir", "write", "type",
        "envia", "enviar", "send", "manda", "mandar", "paga", "pagar", "pay",
        "borra", "borrar", "elimina", "eliminar", "delete", "publica", "publish", "post",
        "haz", "click", "pulsa", "senala", "senalame", "point", "lee", "read",
        "archivo", "file", "documento", "document", "carpeta", "folder", "enlace", "link", "url", "pagina", "web",
    ]

    /// Detects truncated/hesitated launch fragments ("Abre", "Open", "Vuelve a", "Abre Safari y")
    /// so they are ignored instead of being guessed as app launches or spammed to the LLM.
    private static func isIncompleteLaunchFragment(raw: String, normalized: String) -> Bool {
        let words = normalized.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return true }
        for prefix in launchPrefixes {
            if words == prefix.words { return true }
            if words.count > prefix.words.count,
               Array(words.prefix(prefix.words.count)) == prefix.words {
                if raw.hasSuffix("...") || raw.hasSuffix("…") { return true }
                if let last = words.last, trailingIncompleteWords.contains(last) {
                    return true
                }
            }
        }
        return false
    }

    /// Parses an explicit local website open request such as:
    /// - "Abre example.org"
    /// - "Abre https://example.org en Safari"
    /// - "Métete a example.org en Google Chrome"
    /// - "Entra en github.com desde Chrome"
    /// - "Open apple.com in Safari" / "Go to docs.swift.org"
    /// Strictly validates public `https://` URLs only (rejects `file://`, `javascript:`, `data:`,
    /// `http://localhost`, loopback/link-local, embedded credentials, paths, shell syntax, negations).
    /// Conversational filler words stripped before checking explicit local app/URL launch prefixes
    /// (e.g. "Bueno abre Claude", "Vale abre Safari", "Oye métete a Google Chrome").
    private static let leadingFillerWords: Set<String> = [
        "bueno", "vale", "oye", "venga", "eh", "ok", "okay", "hey", "well", "so",
    ]

    private static func stripLeadingFillers(_ words: [String]) -> [String] {
        var result = words
        while result.count > 2, let first = result.first, leadingFillerWords.contains(first) {
            result.removeFirst()
        }
        if result.count > 3 && result[0] == "a" && result[1] == "ver" {
            result.removeFirst(2)
        }
        return result
    }

    private static func parseLocalURLCommand(raw: String, normalized: String) -> LiveParsedCommand? {
        if raw.hasSuffix("...") || raw.hasSuffix("…") { return nil }
        // Reject shell operators, backticks, redirects, or filesystem prefixes.
        let forbiddenShell = ["&&", "||", ";", "|", "`", "$(", ">>", "<<", "~/", "/applications", "/system", "/users"]
        let lowerRaw = raw.lowercased()
        if forbiddenShell.contains(where: { lowerRaw.contains($0) }) { return nil }
        // Reject explicit dangerous schemes immediately.
        let forbiddenSchemes = ["file://", "javascript:", "data:", "ssh://", "ftp://", "mailto:", "tel:", "http://"]
        if forbiddenSchemes.contains(where: { lowerRaw.contains($0) }) { return nil }

        let normWords = stripLeadingFillers(normalized.split(separator: " ").map(String.init))
        guard normWords.count >= 2 else { return nil }
        if let first = normWords.first, negationLeadWords.contains(first) { return nil }
        if normWords.count >= 2 && normWords[0] == "do" && normWords[1] == "not" { return nil }
        if normWords.count >= 2 && normWords[0] == "don" && normWords[1] == "t" { return nil }

        // Require an explicit open/navigate lead phrase (never match bare URLs in random conversation).
        let urlLeadPrefixes: [[String]] = [
            ["por", "favor", "abre"],
            ["ahora", "abre"],
            ["abre", "la", "web"],
            ["abre", "la", "pagina"],
            ["abre"],
            ["abrir"],
            ["metete", "a"],
            ["metete", "en"],
            ["entra", "a"],
            ["entra", "en"],
            ["ve", "a"],
            ["ir", "a"],
            ["please", "open"],
            ["now", "open"],
            ["open"],
            ["go", "to"],
            ["navigate", "to"],
            ["visit"],
        ]
        var matchedLead = false
        for lead in urlLeadPrefixes {
            if normWords.count > lead.count && Array(normWords.prefix(lead.count)) == lead {
                matchedLead = true
                break
            }
        }
        guard matchedLead else { return nil }

        // Extract candidate URL token from the raw string (preserving dots and slashes).
        let rawTokens = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        var urlIndex: Int?
        var sanitizedURL: String?
        for (idx, token) in rawTokens.enumerated() {
            if let valid = sanitizePublicHTTPSURL(token) {
                urlIndex = idx
                sanitizedURL = valid
                break
            }
        }
        guard let foundIdx = urlIndex, let urlString = sanitizedURL else { return nil }

        // Check optional trailing browser specifier ("en Safari", "en Google Chrome", "desde Chrome", "in Safari").
        let trailingRaw = Array(rawTokens.dropFirst(foundIdx + 1))
        var browserQuery: String?
        if !trailingRaw.isEmpty {
            let trailingNorm = normalize(trailingRaw.joined(separator: " ")).split(separator: " ").map(String.init)
            var words = trailingNorm
            if words.count >= 2 && words.suffix(2) == ["por", "favor"] {
                words.removeLast(2)
            } else if words.last == "please" {
                words.removeLast()
            }
            if !words.isEmpty {
                guard let prep = words.first, ["en", "desde", "con", "in", "on", "with", "using"].contains(prep) else {
                    // Extra conversational clauses after the URL (e.g. "abre example.org y busca precios")
                    // belong to the teammate brain, not the bare local URL opener.
                    return nil
                }
                let browserWords = Array(words.dropFirst())
                guard !browserWords.isEmpty, browserWords.count <= 3 else { return nil }
                if browserWords.contains(where: { compoundTaskTokens.contains($0) }) { return nil }
                browserQuery = browserWords.joined(separator: " ")
            }
        }

        return .openURL(urlString: urlString, browserQuery: browserQuery)
    }

    /// Validates and normalizes a public `https://` URL or bare domain (e.g. `example.org`).
    /// Rejects non-HTTPS schemes, loopback/link-local hosts, credentials, and invalid TLDs.
    public static func sanitizePublicHTTPSURL(_ rawToken: String) -> String? {
        let trimSet = CharacterSet(charactersIn: ".,!?;:()[]{}<>\"'«»“”")
        let candidate = rawToken.trimmingCharacters(in: trimSet)
        guard !candidate.isEmpty, candidate.count <= 256 else { return nil }
        guard !candidate.contains("@") else { return nil }

        let lowered = candidate.lowercased()
        let withScheme: String
        if lowered.hasPrefix("https://") {
            withScheme = candidate
        } else if lowered.contains("://") || lowered.contains(":") {
            // Explicitly reject http://, file://, javascript:, data:, ssh://, etc.
            return nil
        } else {
            // Bare domain must look like `host.tld` (no leading/trailing dot, letters-only TLD >= 2 chars).
            guard candidate.contains("."), !candidate.hasPrefix("."), !candidate.hasSuffix(".") else { return nil }
            guard !candidate.hasPrefix("/") else { return nil }
            withScheme = "https://\(candidate)"
        }

        guard let components = URLComponents(string: withScheme),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        // Reject loopback, link-local, or bare IP addresses.
        if host == "localhost" || host.hasSuffix(".local") || host == "127.0.0.1" || host == "::1" || host.hasPrefix("169.254.") {
            return nil
        }
        let hostLabels = host.split(separator: ".")
        guard hostLabels.count >= 2,
              let tld = hostLabels.last,
              tld.count >= 2,
              tld.count <= 12,
              tld.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return nil
        }
        // Reject common macOS file extensions so "Safari.app" or "notes.md" never parse as websites.
        let fileExtensions: Set<String> = ["app", "md", "txt", "pdf", "png", "jpg", "jpeg", "swift", "json", "zip", "dmg", "pkg", "sh", "py", "js", "ts", "tsx", "html", "css", "csv", "doc", "docx", "xls", "xlsx"]
        if fileExtensions.contains(String(tld)) {
            return nil
        }
        return components.url?.absoluteString
    }

    private static func parseLocalAppCommand(raw: String, normalized: String) -> LiveParsedCommand? {
        // Reject trailing ellipsis (incomplete utterance).
        if raw.hasSuffix("...") || raw.hasSuffix("…") { return nil }
        // Reject URLs, domains, file paths, or shell syntax.
        if containsURLPathOrShellSyntax(raw) { return nil }

        let words = stripLeadingFillers(normalized.split(separator: " ").map(String.init))
        guard words.count >= 2 else { return nil }

        // Reject negations ("no abras Safari", "do not open Safari", "don't open Safari", "nunca abras Safari").
        if let first = words.first, negationLeadWords.contains(first) { return nil }
        if words.count >= 2 && words[0] == "do" && words[1] == "not" { return nil }
        if words.count >= 2 && words[0] == "don" && words[1] == "t" { return nil }

        // Match an explicit launch/focus prefix.
        for prefix in launchPrefixes {
            guard words.count > prefix.words.count else { continue }
            guard Array(words.prefix(prefix.words.count)) == prefix.words else { continue }

            var targetWords = Array(words.dropFirst(prefix.words.count))
            // Preserve legitimate app names starting with "App " (e.g. "Abre App Store",
            // "Abre la App Store", "Open App Store") when a prefix consumed "app".
            if prefix.words.last == "app", targetWords.first == "store" {
                targetWords.insert("app", at: 0)
            }
            // Strip optional polite suffix ("por favor" / "please").
            if targetWords.count >= 2 && targetWords.suffix(2) == ["por", "favor"] {
                targetWords.removeLast(2)
            } else if targetWords.last == "please" {
                targetWords.removeLast()
            }
            // If the matched prefix ended in "app"/"aplicacion", also strip a leading "de"
            // (e.g. "Abre la app de Mail" / "Abre la aplicación de Notas" -> "mail" / "notas").
            if let prefixLast = prefix.words.last,
               ["app", "aplicacion"].contains(prefixLast),
               targetWords.count >= 2,
               targetWords.first == "de" {
                targetWords.removeFirst()
            }
            // Strip optional leading articles/possessives ONLY if followed by a real app name
            // (e.g. "métete en mi mail" -> "mail", "abre mis notas" -> "notas", "open my Mail" -> "mail").
            var strippedLeadingDeterminer = false
            if targetWords.count >= 2,
               let first = targetWords.first,
               ["el", "la", "los", "las", "mi", "mis", "the", "my"].contains(first) {
                targetWords.removeFirst()
                strippedLeadingDeterminer = true
            }
            // Strip optional "app"/"aplicacion" (+ optional "de") when it precedes an app name,
            // while never mangling legitimate names such as "App Store".
            if targetWords.count >= 2,
               let first = targetWords.first,
               ["app", "aplicacion"].contains(first) {
                if targetWords.count >= 3, targetWords[1] == "de" {
                    targetWords.removeFirst(2)
                } else if strippedLeadingDeterminer, targetWords[1] != "store" {
                    targetWords.removeFirst()
                }
            }

            guard !targetWords.isEmpty, targetWords.count <= 4 else { return nil }
            // Reject dangling articles/conjunctions or single-character fragments.
            if let last = targetWords.last, trailingIncompleteWords.contains(last) { return nil }
            if targetWords.count == 1 && targetWords[0].count < 2 { return nil }
            // Reject compound instructions / non-app objects ("abre Safari y busca hoteles", "abre el archivo").
            if targetWords.contains(where: { compoundTaskTokens.contains($0) }) { return nil }

            let query = targetWords.joined(separator: " ")
            return .openOrFocusApp(query: query, isSwitch: prefix.isSwitch)
        }
        return nil
    }

    private static func containsQuotesOrReportedSpeech(_ raw: String) -> Bool {
        let quoteChars: Set<Character> = ["\"", "'", "«", "»", "“", "”", "‘", "’"]
        // Allow standard English contractions ("don't", "can't") to be caught by negation rather than quotes,
        // while rejecting quotation marks around phrases.
        let strippedContractions = raw
            .replacingOccurrences(of: "don't", with: "dont", options: .caseInsensitive)
            .replacingOccurrences(of: "don’t", with: "dont", options: .caseInsensitive)
        if strippedContractions.contains(where: { quoteChars.contains($0) }) {
            return true
        }
        let norm = normalize(raw)
        let reportedPrefixes = [
            "dijo ", "dice ", "decia ", "el texto dice ", "cita ", "escribe ", "pon el texto ",
            "he said ", "she said ", "they said ", "it says ", "quote ", "write ", "type ",
        ]
        return reportedPrefixes.contains { norm.hasPrefix($0) }
    }

    private static func isNegatedControl(_ norm: String) -> Bool {
        let prefixes = ["no ", "nunca ", "jamas ", "sin ", "do not ", "don t ", "dont ", "never ", "not "]
        return prefixes.contains { norm.hasPrefix($0) }
    }

    private static func containsURLPathOrShellSyntax(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        let forbiddenSubstrings = [
            "://", "http:", "https:", "www.",
            ".com", ".org", ".net", ".io", ".es", ".dev", ".co", ".gov", ".edu",
            "/", "\\", "~", ";", "|", "&", "`", "$", ">", "<",
        ]
        return forbiddenSubstrings.contains { lower.contains($0) }
    }

    private static func looksLikeCorrection(_ norm: String) -> Bool {
        let correctionPrefixes = [
            "mejor ", "no mejor ", "en vez de ", "en lugar de ", "cambia a ", "cambialo a ",
            "no ", "espera ", "quiero decir ", "corrijo ", "perdona ",
            "actually ", "instead ", "better ", "no actually ", "wait ", "change it to ", "make it ",
        ]
        return correctionPrefixes.contains { norm.hasPrefix($0) }
    }
}
