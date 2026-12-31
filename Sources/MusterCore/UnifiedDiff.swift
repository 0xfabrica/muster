import Foundation

/// A change to one text file as people read it, whole: every line that goes and comes, with three
/// lines around. What an approval shows, so it never leaves anything out.
///
/// Lines are told apart by their bytes. Swift calls two strings equal when they look the same, and a
/// change between those is a change too.
enum UnifiedDiff {
    /// A line, and whether it ends as lines do. Only the last one of a file may not.
    private struct Line: Hashable {
        let bytes: [UInt8]
        let ended: Bool
        var text: String { String(decoding: bytes, as: UTF8.self) }
    }

    /// What comes after a line without an end. No line of a file can look like it here: those start with
    /// a space, a plus or a minus.
    static let noLineEnd = "\\ No line end"

    /// Empty only when the two are the same, byte by byte. Everything in it that is the file's own is
    /// written with nothing hidden.
    static func make(from old: String, to new: String) -> String {
        let (old, new) = (lines(old), lines(new))
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }

        // One line for each of the result: kept, gone or come, in order.
        var marks: [(mark: Character, line: Line)] = old[..<head].map { (" ", $0) }
        let (before, after) = (Array(old[head..<(old.count - tail)]), Array(new[head..<(new.count - tail)]))
        if before.count * after.count > 4_000_000 {
            // Too long to look for what stayed inside: all of it goes and all of it comes.
            marks += before.map { ("-", $0) } + after.map { ("+", $0) }
        } else {
            let change = after.difference(from: before)
            var gone: Set<Int> = [], come: Set<Int> = []
            for step in change {
                switch step {
                case let .remove(offset, _, _): gone.insert(offset)
                case let .insert(offset, _, _): come.insert(offset)
                }
            }
            var (left, right) = (0, 0)
            while left < before.count || right < after.count {
                if left < before.count, gone.contains(left) {
                    marks.append(("-", before[left]))
                    left += 1
                } else if right < after.count, come.contains(right) {
                    marks.append(("+", after[right]))
                    right += 1
                } else {
                    marks.append((" ", before[left]))
                    left += 1
                    right += 1
                }
            }
        }
        marks += old[(old.count - tail)...].map { (" ", $0) }

        let changed = marks.indices.filter { marks[$0].mark != " " }
        guard !changed.isEmpty else { return "" }
        var shown: [Range<Int>] = []
        for row in changed {
            let near = max(0, row - 3)..<min(marks.count, row + 4)
            if let last = shown.last, near.lowerBound <= last.upperBound {
                shown[shown.count - 1] = last.lowerBound..<max(last.upperBound, near.upperBound)
            } else {
                shown.append(near)
            }
        }
        var out: [String] = []
        var (left, right, row) = (1, 1, 0)
        for hunk in shown {
            left += hunk.lowerBound - row
            right += hunk.lowerBound - row
            row = hunk.upperBound
            let body = marks[hunk]
            let (minus, plus) = (body.filter { $0.mark != "+" }.count, body.filter { $0.mark != "-" }.count)
            out.append("@@ -\(minus == 0 ? left - 1 : left),\(minus) +\(plus == 0 ? right - 1 : right),\(plus) @@")
            for (mark, line) in body {
                out.append("\(mark)\(line.text.withNothingHidden)")
                if !line.ended { out.append(noLineEnd) }
            }
            left += minus
            right += plus
        }
        return out.joined(separator: "\n")
    }

    /// By bytes, so that a carriage return before a line end stays in its line and is shown.
    private static func lines(_ text: String) -> [Line] {
        var parts = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map(Array.init)
        let last = parts.removeLast()
        return parts.map { Line(bytes: $0, ended: true) } + (last.isEmpty ? [] : [Line(bytes: last, ended: false)])
    }
}

extension String {
    /// Whether they are the same text to a file. `==` also says yes to two that only look the same.
    func isSameBytes(as other: String) -> Bool { utf8.elementsEqual(other.utf8) }

    /// The text with whatever cannot be seen, changes how the rest is seen, or looks like something it
    /// is not, written out: ⟨U+202E⟩. For what a person is asked to approve. Two texts that are not the
    /// same never come out the same: the bracket itself is written out, and so is a letter put together
    /// from pieces when there is a whole one that looks just like it.
    var withNothingHidden: String {
        var out = ""
        for character in self {
            let scalars = character.unicodeScalars
            // A return and a line end are one character here, and two in the file.
            let inPieces = !scalars.elementsEqual(String(character).precomposedStringWithCanonicalMapping.unicodeScalars)
            // A mark with no letter of its own would land on whatever we write before it.
            let isLoose = [.nonspacingMark, .spacingMark, .enclosingMark].contains(scalars.first!.properties.generalCategory)
            for scalar in scalars {
                if isLoose {
                    out += "⟨U+\(Swift.String(scalar.value, radix: 16, uppercase: true))⟩"
                } else if scalar == "\n" || scalar == "\t" || (!inPieces && Self.canBeSeen(scalar)) || (inPieces && scalar.isASCII && Self.canBeSeen(scalar)) {
                    out.unicodeScalars.append(scalar)
                } else {
                    out += "⟨U+\(Swift.String(scalar.value, radix: 16, uppercase: true))⟩"
                }
            }
        }
        return out
    }

    /// The same in one line, for a value beside others: it cannot pass for the next one.
    var asOneShownLine: String { withNothingHidden.replacingOccurrences(of: "\n", with: "⟨U+A⟩").replacingOccurrences(of: "\t", with: "⟨U+9⟩") }

    /// Someone else's words among ours.
    var quoted: String { "“\(asOneShownLine)”" }

    private static func canBeSeen(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: false
        case .spaceSeparator: scalar == " "
        default: scalar != "⟨" && !scalar.properties.isDefaultIgnorableCodePoint
        }
    }
}
