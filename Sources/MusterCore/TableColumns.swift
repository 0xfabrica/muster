/// How a table shares its width: short columns keep the room their text asks for, long ones split
/// the rest evenly and wrap.
public enum TableColumns {
    /// The narrowest each column may get: its own text when short, `floor` when long.
    public static func narrowest(_ ideal: [Double], floor: Double) -> [Double] {
        ideal.map { min($0, floor) }
    }

    /// Widths that add up to `available`, or the narrowest ones when not even those fit.
    public static func widths(ideal: [Double], available: Double, floor: Double) -> [Double] {
        guard !ideal.isEmpty else { return [] }
        let narrowest = narrowest(ideal, floor: floor)
        guard narrowest.reduce(0, +) < available else { return narrowest }
        let slack = available - ideal.reduce(0, +)
        if slack >= 0 { return ideal.map { $0 + slack / Double(ideal.count) } }

        var widths = ideal
        var left = available
        for (done, column) in ideal.indices.sorted(by: { ideal[$0] < ideal[$1] }).enumerated() {
            widths[column] = min(ideal[column], left / Double(ideal.count - done))
            left -= widths[column]
        }
        return widths
    }
}
