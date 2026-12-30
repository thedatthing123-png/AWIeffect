import Foundation

/// Resolve source indices before any parent-dependent transform conversion. Keep valid
/// branches of a malformed graph, breaking only the closing edge of each cycle.
enum ImportedParentLinks {
    static func resolved(_ candidates: [Int?], invalid: (Int) -> Void) -> [Int?] {
        var parents = candidates
        var state = Array(repeating: UInt8(0), count: candidates.count)
        for start in parents.indices where state[start] == 0 {
            var branch: [Int] = []
            var i = start
            while state[i] == 0 {
                state[i] = 1
                branch.append(i)
                guard let next = parents[i] else { break }
                guard parents.indices.contains(next), state[next] != 1 else {
                    parents[i] = nil
                    invalid(i)
                    break
                }
                i = next
            }
            for index in branch { state[index] = 2 }
        }
        return parents
    }
}
