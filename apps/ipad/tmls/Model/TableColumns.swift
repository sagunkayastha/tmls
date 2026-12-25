import Foundation

/// How the columns of a table share its width: a short column gets what its text needs, the long ones
/// the rest, and no column is narrower than its longest word.
enum TableColumns {
    /// - ideal: the width of each column with every cell on one line
    /// - floor: the width of its longest word
    static func least(ideal: [CGFloat], floor: [CGFloat]) -> CGFloat { zip(ideal, floor).reduce(0) { $0 + min($1.0, $1.1) } }

    static func widths(ideal: [CGFloat], floor: [CGFloat], in width: CGFloat) -> [CGFloat] {
        let floor = zip(ideal, floor).map(min)
        let whole = ideal.reduce(0, +)
        // Everything on one line: what is left over goes to each by its size
        if whole <= width { return whole > 0 ? ideal.map { $0 * width / whole } : ideal }
        if floor.reduce(0, +) >= width { return floor }
        // One width for all, but none under its longest word or over its text, so that together they
        // fill the table. The sum grows with that width: found by halving.
        func widths(_ common: CGFloat) -> [CGFloat] { zip(ideal, floor).map { min(max(common, $1), $0) } }
        var (low, high) = (CGFloat(0), width)
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if widths(middle).reduce(0, +) > width { high = middle } else { low = middle }
        }
        return widths(low)
    }
}
