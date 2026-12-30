import Foundation

/// A light drawn with dots of one color: where it is brighter there are more of them, on a fixed
/// grid (ordered dithering). Pure arithmetic, so it runs off the main actor.
public struct DotLight: Equatable, Sendable {
    /// Where the light comes from, 0...1 across and down.
    public var x: Double
    public var y: Double
    /// How far it reaches, in heights of the field.
    public var reach: Double
    public var strength: Double
    /// How much the light ripples as it moves; 0 holds it still.
    public var ripple: Double

    public init(x: Double, y: Double, reach: Double = 1, strength: Double = 0.7, ripple: Double = 0) {
        self.x = x
        self.y = y
        self.reach = reach
        self.strength = strength
        self.ripple = ripple
    }

    /// How bright it is at a point, 0...1. `phase` goes round once per loop, so 0 and 1 are the same.
    public func level(atX u: Double, y v: Double, aspect: Double, phase: Double) -> Double {
        let turn = phase * 2 * .pi
        // The source itself wanders a little, and two waves cross it: it breathes without a pattern
        // the eye can follow.
        let dx = (u - x - ripple * 0.10 * cos(turn)) * aspect
        let dy = v - y - ripple * 0.08 * sin(turn)
        let distance = (dx * dx + dy * dy).squareRoot() / reach
        guard distance < 1 else { return 0 }
        let falloff = (1 - distance) * (1 - distance) * (1 + 2 * distance)
        let waves = sin(5 * u + 7 * v - turn) + sin(9 * v - 4 * u + turn)
        return min(1, max(0, falloff * (strength + ripple * 0.16 * waves)))
    }
}

public enum DotDither {
    /// The order in which the cells of an 8 × 8 tile fill, spread so that any density looks even.
    public static let order: [Double] = (0..<64).map { index in
        let x = index % 8, y = index / 8
        var value = 0
        for bit in 0..<3 {
            let shift = 2 * (2 - bit)
            let column = (x >> bit) & 1, row = (y >> bit) & 1
            value |= ((column ^ row) << 1 | row) << shift
        }
        return (Double(value) + 0.5) / 64
    }

    /// One byte a cell, row by row: how opaque its dot is, 0 for none.
    public static func cells(_ light: DotLight, columns: Int, rows: Int, phase: Double = 0) -> [UInt8] {
        guard columns > 0, rows > 0 else { return [] }
        let aspect = Double(columns) / Double(rows)
        var cells = [UInt8](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            let v = Double(row) / Double(rows)
            for column in 0..<columns {
                let level = light.level(atX: Double(column) / Double(columns), y: v, aspect: aspect, phase: phase)
                if level > order[(row % 8) * 8 + column % 8] {
                    cells[row * columns + column] = UInt8(255 * (0.3 + 0.7 * level))
                }
            }
        }
        return cells
    }
}
