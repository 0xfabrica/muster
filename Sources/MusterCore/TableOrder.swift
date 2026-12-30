import Foundation

/// Sorting changes the presentation only. Row actions still use the original index.
public struct TableOrder: Equatable, Sendable {
    public private(set) var column: Int?
    public private(set) var descending = false
    public init() {}

    public mutating func cycle(_ index: Int) {
        if column != index { column = index; descending = false }
        else if !descending { descending = true }
        else { self = Self() }
    }

    public func indices(_ rows: [[String]]) -> [Int] {
        guard let column, column >= 0 else { return Array(rows.indices) }
        let values = rows.map { $0.indices.contains(column) ? $0[column].trimmingCharacters(in: .whitespaces) : "" }
        let numbers = values.map(Self.number)
        let numeric = values.indices.allSatisfy { values[$0].isEmpty || numbers[$0] != nil }
        return rows.indices.sorted { a, b in
            if values[a].isEmpty || values[b].isEmpty { return !values[a].isEmpty }
            if numeric, let x = numbers[a], let y = numbers[b] { return descending ? x > y : x < y }
            return values[a].localizedStandardCompare(values[b]) == (descending ? .orderedDescending : .orderedAscending)
        }
    }

    private static func number(_ value: String) -> Double? {
        var raw = String(value.filter { !" €$£%".contains($0) })
        if let comma = raw.lastIndex(of: ",") {
            if let dot = raw.lastIndex(of: "."), dot < comma {
                raw.removeAll { $0 == "." }
            }
            if !raw.contains("."), raw.filter({ $0 == "," }).count == 1,
               let split = raw.firstIndex(of: ","), raw[raw.index(after: split)...].count != 3 {
                raw.replaceSubrange(split...split, with: ".")
            }
            raw.removeAll { $0 == "," }
        }
        guard let n = Double(raw), n.isFinite else { return nil }
        return n
    }
}

/// The rows a search leaves, by the words typed: every one of them, in any cell, accents aside.
public enum TableSearch {
    public static func indices(_ rows: [[String]], matching query: String) -> [Int] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return Array(rows.indices) }
        return rows.indices.filter { row in
            words.allSatisfy { word in
                rows[row].contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
        }
    }
}

/// What a cell says about how something stands, so it can carry the color of it.
public enum TableStatus: Sendable {
    case good, waiting, bad, neutral

    private static let words: [TableStatus: Set<String>] = [
        .good: ["approved", "done", "ok", "okay", "active", "passed", "pass", "live", "ready", "paid", "sent", "completed", "complete", "resolved", "merged", "published",
                "aprobado", "aprobada", "hecho", "hecha", "listo", "lista", "activo", "activa", "pagado", "pagada", "enviado", "enviada", "completado", "completada", "resuelto", "resuelta", "publicado", "publicada"],
        .waiting: ["pending", "waiting", "in progress", "needs review", "in review", "review", "draft", "scheduled", "paused", "open", "partial",
                   "pendiente", "en curso", "en progreso", "en revision", "por revisar", "revisar", "borrador", "programado", "programada", "pausado", "pausada", "parcial"],
        .bad: ["failed", "fail", "blocked", "error", "rejected", "revoke", "revoked", "overdue", "expired", "cancelled", "canceled", "missing", "broken",
               "fallido", "fallida", "fallo", "bloqueado", "bloqueada", "rechazado", "rechazada", "vencido", "vencida", "caducado", "caducada", "cancelado", "cancelada", "roto", "rota"],
    ]

    private static func plain(_ cell: String) -> String {
        cell.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    public static func of(_ cell: String) -> TableStatus {
        let word = plain(cell)
        return words.first { $0.value.contains(word) }?.key ?? .neutral
    }

    /// A column of states: short words, most of them known. One known word among prose is not one.
    public static func isColumn(_ cells: [String]) -> Bool {
        let filled = cells.filter { !plain($0).isEmpty }
        guard !filled.isEmpty, filled.allSatisfy({ $0.count <= 24 && $0.split(separator: " ").count <= 3 }) else { return false }
        return filled.count { of($0) != .neutral } * 3 >= filled.count * 2
    }
}
