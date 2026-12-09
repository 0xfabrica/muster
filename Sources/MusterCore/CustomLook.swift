import Foundation

/// A character shape brought in from outside: one outline in a 100 × 100 box and where the eyes
/// sit. Read from the open avatar format (a JSON with `body.path` and `eyes`), drawn by Muster in
/// its own plush style with its own eyes and moods (ADR 0032).
public struct CustomLook: Codable, Equatable, Sendable {
    public var name: String
    /// SVG path data, in a 0…100 box.
    public var path: String
    /// The eyes' center, in the same box.
    public var eyeX: Double
    public var eyeY: Double
    /// The distance between the eyes, in the box.
    public var eyeSpacing: Double
    /// 1 is the usual size.
    public var eyeScale: Double

    public init(name: String, path: String, eyeX: Double = 50, eyeY: Double = 46, eyeSpacing: Double = 15, eyeScale: Double = 1) {
        self.name = name
        self.path = path
        self.eyeX = eyeX
        self.eyeY = eyeY
        self.eyeSpacing = eyeSpacing
        self.eyeScale = eyeScale
    }

    /// Longer paths are refused: a character is one outline, not a drawing.
    static let pathLimit = 8_000

    /// Reads one avatar in the open format. Anything that is not one closed-enough outline with
    /// sensible eyes is refused with a reason.
    public static func read(_ data: Data) throws -> CustomLook {
        struct File: Decodable {
            struct Body: Decodable { let path: String }
            struct Eyes: Decodable { let x: Double?; let y: Double?; let spacing: Double?; let scale: Double? }
            let name: String?
            let id: String?
            let body: Body
            let eyes: Eyes?
        }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { throw CustomLookError.unreadable }
        let path = file.body.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, path.count <= pathLimit else { throw CustomLookError.tooLong }
        let commands = try SVGPath.parse(path)
        guard commands.count >= 3 else { throw CustomLookError.empty }
        let look = CustomLook(
            name: (file.name ?? file.id ?? "Imported").trimmingCharacters(in: .whitespaces),
            path: path,
            eyeX: file.eyes?.x ?? 50, eyeY: file.eyes?.y ?? 46,
            eyeSpacing: file.eyes?.spacing ?? 15, eyeScale: file.eyes?.scale ?? 1
        )
        guard (0...100).contains(look.eyeX), (0...100).contains(look.eyeY),
              (2...45).contains(look.eyeSpacing), (0.3...3).contains(look.eyeScale)
        else { throw CustomLookError.eyes }
        return look
    }
}

public enum CustomLookError: LocalizedError, Equatable {
    case unreadable, tooLong, empty, eyes
    case path(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable: "That isn't an avatar. Copy one from an avatar editor as JSON, with a body path and eyes."
        case .tooLong: "That outline is too long to be one character."
        case .empty: "That outline has nothing to draw."
        case .eyes: "The eyes in that avatar are outside the box or the wrong size."
        case let .path(reason): "The outline can't be read: \(reason)."
        }
    }
}

/// SVG path data as absolute moves, lines, cubic curves and closes, which any drawing API can
/// replay. Arcs and quadratic curves are turned into cubics on the way.
public enum SVGPath {
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }

    public enum Command: Equatable, Sendable {
        case move(Point)
        case line(Point)
        case cubic(Point, Point, Point)
        case close
    }

    public static func parse(_ text: String) throws -> [Command] {
        var tokens = Tokens(text)
        var commands: [Command] = []
        var current = Point(0, 0)
        var start = Point(0, 0)
        /// The last control point, for the smooth curves that mirror it.
        var lastCubic: Point?
        var lastQuad: Point?
        var letter: Character?

        while !tokens.atEnd {
            if let written = tokens.peekLetter() {
                tokens.takeLetter()
                letter = written
            }
            // Numbers with no command before them, or after a close, are an error.
            guard let next = letter else { throw CustomLookError.path("numbers without a command") }
            let relative = next.isLowercase
            func point() throws -> Point {
                let x = try tokens.number(), y = try tokens.number()
                return relative ? Point(current.x + x, current.y + y) : Point(x, y)
            }
            var cubic: Point?
            var quad: Point?
            switch next.uppercased() {
            case "M":
                current = try point()
                start = current
                commands.append(.move(current))
                // Pairs after a move are lines.
                letter = relative ? "l" : "L"
            case "L":
                current = try point()
                commands.append(.line(current))
            case "H":
                let x = try tokens.number()
                current = Point(relative ? current.x + x : x, current.y)
                commands.append(.line(current))
            case "V":
                let y = try tokens.number()
                current = Point(current.x, relative ? current.y + y : y)
                commands.append(.line(current))
            case "C":
                let c1 = try point(), c2 = try point(), end = try point()
                commands.append(.cubic(c1, c2, end))
                cubic = c2
                current = end
            case "S":
                let c1 = lastCubic.map { Point(2 * current.x - $0.x, 2 * current.y - $0.y) } ?? current
                let c2 = try point(), end = try point()
                commands.append(.cubic(c1, c2, end))
                cubic = c2
                current = end
            case "Q":
                let control = try point(), end = try point()
                commands.append(quadratic(from: current, control, end))
                quad = control
                current = end
            case "T":
                let control = lastQuad.map { Point(2 * current.x - $0.x, 2 * current.y - $0.y) } ?? current
                let end = try point()
                commands.append(quadratic(from: current, control, end))
                quad = control
                current = end
            case "A":
                let rx = try tokens.number(), ry = try tokens.number(), rotation = try tokens.number()
                let large = try tokens.flag(), sweep = try tokens.flag()
                let end = try point()
                commands += arc(from: current, to: end, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
                current = end
            case "Z":
                commands.append(.close)
                current = start
                letter = nil
            default:
                throw CustomLookError.path("unknown command \(next)")
            }
            lastCubic = cubic
            lastQuad = quad
            if commands.count > 4_000 { throw CustomLookError.tooLong }
        }
        guard case .move = commands.first else { throw CustomLookError.path("it must start with a move") }
        return commands
    }

    private static func quadratic(from start: Point, _ control: Point, _ end: Point) -> Command {
        .cubic(
            Point(start.x + 2 / 3 * (control.x - start.x), start.y + 2 / 3 * (control.y - start.y)),
            Point(end.x + 2 / 3 * (control.x - end.x), end.y + 2 / 3 * (control.y - end.y)),
            end
        )
    }

    /// An elliptical arc as cubic curves, at most a quarter turn each (SVG implementation notes, F.6).
    private static func arc(from p0: Point, to p1: Point, rx: Double, ry: Double, rotation: Double, large: Bool, sweep: Bool) -> [Command] {
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0, p0 != p1 else { return [.line(p1)] }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var factor = sqrt(max(0, numerator / denominator))
        if large == sweep { factor = -factor }
        let cx1 = factor * rx * y1 / ry, cy1 = -factor * ry * x1 / rx
        let cx = cosPhi * cx1 - sinPhi * cy1 + (p0.x + p1.x) / 2
        let cy = sinPhi * cx1 + cosPhi * cy1 + (p0.y + p1.y) / 2
        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }
        let pieces = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / Double(pieces)
        let k = 4 / 3 * tan(step / 4)
        func onEllipse(_ t: Double) -> (Point, Point) {
            let x = rx * cos(t), y = ry * sin(t)
            let point = Point(cx + cosPhi * x - sinPhi * y, cy + sinPhi * x + cosPhi * y)
            let tx = -rx * sin(t), ty = ry * cos(t)
            return (point, Point(cosPhi * tx - sinPhi * ty, sinPhi * tx + cosPhi * ty))
        }
        var commands: [Command] = []
        var t = theta
        for _ in 0..<pieces {
            let (a, da) = onEllipse(t)
            let (b, db) = onEllipse(t + step)
            commands.append(.cubic(Point(a.x + k * da.x, a.y + k * da.y), Point(b.x - k * db.x, b.y - k * db.y), b))
            t += step
        }
        // Land exactly on the end the path asked for.
        if case let .cubic(c1, c2, _) = commands.last { commands[commands.count - 1] = .cubic(c1, c2, p1) }
        return commands
    }

    /// Letters and numbers out of path data, where "10-5", "1.5.5" and "1e-3" are all legal.
    private struct Tokens {
        let characters: [Character]
        var index = 0
        init(_ text: String) { characters = Array(text) }

        mutating func skipSeparators() {
            while index < characters.count, characters[index].isWhitespace || characters[index] == "," { index += 1 }
        }

        var atEnd: Bool {
            mutating get { skipSeparators(); return index >= characters.count }
        }

        mutating func peekLetter() -> Character? {
            skipSeparators()
            guard index < characters.count, characters[index].isLetter, characters[index] != "e", characters[index] != "E" else { return nil }
            return characters[index]
        }

        mutating func takeLetter() { index += 1 }

        mutating func number() throws -> Double {
            skipSeparators()
            var text = ""
            var seenDot = false, seenExponent = false
            while index < characters.count {
                let character = characters[index]
                if character.isNumber {
                    text.append(character)
                } else if (character == "-" || character == "+") && (text.isEmpty || text.last == "e" || text.last == "E") {
                    text.append(character)
                } else if character == ".", !seenDot, !seenExponent {
                    seenDot = true
                    text.append(character)
                } else if (character == "e" || character == "E"), !seenExponent, !text.isEmpty {
                    seenExponent = true
                    text.append(character)
                } else {
                    break
                }
                index += 1
            }
            guard let value = Double(text), value.isFinite else { throw CustomLookError.path("a number is missing") }
            return value
        }

        /// Arc flags may run together: "a10 10 0 0110 10".
        mutating func flag() throws -> Bool {
            skipSeparators()
            guard index < characters.count, characters[index] == "0" || characters[index] == "1" else {
                throw CustomLookError.path("an arc flag is missing")
            }
            defer { index += 1 }
            return characters[index] == "1"
        }
    }
}

/// A shape back in the open format, to check an imported one the same way as a pasted one.
enum CustomLookExport {
    static func json(_ look: CustomLook) -> Data {
        let object: [String: Any] = [
            "version": 1, "name": look.name, "body": ["path": look.path],
            "eyes": ["x": look.eyeX, "y": look.eyeY, "spacing": look.eyeSpacing, "scale": look.eyeScale],
        ]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}
