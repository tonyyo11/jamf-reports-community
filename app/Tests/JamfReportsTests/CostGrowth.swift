import XCTest

/// A guard that work does not grow with the square of its input, with no clock limit to trip on
/// a busy machine: the same work is timed at two sizes and the large size is held to a multiple
/// of what linear growth from the small one predicts. A slow or loaded machine slows both
/// timings alike, and each is the best of several runs, so a pause that hits one run does not
/// decide. `MembershipByKeysTests` made the same comparison by hand first.
enum CostGrowth {
    /// Seconds `work` takes.
    static func seconds(_ work: () throws -> Void) rethrows -> Double {
        let took = try ContinuousClock().measure(work)
        return Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
    }

    /// Fails when `measure(large)` takes more than `slack` times `large / small` times
    /// `measure(small)`: linear growth lands near 1, a square near `large / small`, so keep
    /// `large / small` well past `slack`. `measure` returns the seconds the work took at a size
    /// (`seconds` times a block, so setup stays out of the figure) and asserts what the work
    /// produced. One untimed run at the small size warms what the first call builds. A large
    /// size that finishes inside `floor` seconds passes: below it the timer's grain, not the
    /// growth, would decide, and the sizes must make a square cost many times the floor.
    static func assertLinear(
        small: Int, large: Int, runs: Int = 3, slack: Double = 2, floor: Double = 0.25,
        _ message: @autoclosure () -> String = "",
        file: StaticString = #filePath, line: UInt = #line,
        measure: (Int) throws -> Double
    ) throws {
        precondition(large > small * 4, "the sizes must tell linear from quadratic growth")
        _ = try measure(small)
        func best(_ size: Int) throws -> Double {
            var best = Double.infinity
            for _ in 0..<runs { best = min(best, try measure(size)) }
            return best
        }
        let smallest = try best(small)
        let largest = try best(large)
        let limit = slack * Double(large) / Double(small) * smallest
        XCTAssert(
            largest <= floor || largest <= limit,
            "\(message()) \(small) took \(smallest) s, \(large) took \(largest) s, "
                + "limit \(limit) s", file: file, line: line)
    }
}
