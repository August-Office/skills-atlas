import Foundation

public struct DiffLine: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case context, added, removed }
    public let kind: Kind
    public let text: String
    /// 1-based line number in the old text, for context and removed lines.
    public let oldLine: Int?
    /// 1-based line number in the new text, for context and added lines.
    public let newLine: Int?
}

/// A unified-diff hunk. Starts are 1-based, as in `@@ -oldStart,oldCount +newStart,newCount @@`.
public struct DiffHunk: Hashable, Sendable {
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let lines: [DiffLine]

    public var header: String { "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" }
}

/// Line-level diff using Myers' O(ND) algorithm, after trimming the common prefix and suffix.
///
/// The edit distance is capped (`maxEdits`) so a pathological pair of files can't use unbounded
/// memory; past the cap the differing middle is reported as one removal followed by one addition.
public enum TextDiff {
    public static let maxEdits = 4_000

    public static func lines(_ text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    public static func hunks(old: String, new: String, context: Int = 3) -> [DiffHunk] {
        hunks(old: lines(old), new: lines(new), context: context)
    }

    enum Operation: Equatable { case equal(Int, Int), delete(Int), insert(Int) }

    public static func hunks(old: [String], new: [String], context: Int = 3) -> [DiffHunk] {
        let operations = edits(old, new)
        let changed = operations.indices.filter { if case .equal = operations[$0] { false } else { true } }
        guard !changed.isEmpty else { return [] }

        // Merge changes whose context windows touch.
        var ranges: [ClosedRange<Int>] = []
        for index in changed {
            let range = max(0, index - context)...min(operations.count - 1, index + context)
            if let last = ranges.last, range.lowerBound <= last.upperBound + 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                ranges.append(range)
            }
        }

        return ranges.map { range in
            var lines: [DiffLine] = []
            var oldStart: Int?, newStart: Int?
            var oldCount = 0, newCount = 0
            // Position before the hunk, for empty sides.
            var oldBefore = 0, newBefore = 0
            for operation in operations[..<range.lowerBound] {
                switch operation {
                case .equal: oldBefore += 1; newBefore += 1
                case .delete: oldBefore += 1
                case .insert: newBefore += 1
                }
            }
            for operation in operations[range] {
                switch operation {
                case .equal(let o, let n):
                    lines.append(DiffLine(kind: .context, text: old[o], oldLine: o + 1, newLine: n + 1))
                    oldStart = oldStart ?? o + 1; newStart = newStart ?? n + 1
                    oldCount += 1; newCount += 1
                case .delete(let o):
                    lines.append(DiffLine(kind: .removed, text: old[o], oldLine: o + 1, newLine: nil))
                    oldStart = oldStart ?? o + 1
                    oldCount += 1
                case .insert(let n):
                    lines.append(DiffLine(kind: .added, text: new[n], oldLine: nil, newLine: n + 1))
                    newStart = newStart ?? n + 1
                    newCount += 1
                }
            }
            // As in unified diff, an empty side starts at the line before it.
            return DiffHunk(oldStart: oldStart ?? oldBefore, oldCount: oldCount,
                            newStart: newStart ?? newBefore, newCount: newCount, lines: lines)
        }
    }

    static func edits(_ a: [String], _ b: [String]) -> [Operation] {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let middleA = Array(a[prefix..<(a.count - suffix)])
        let middleB = Array(b[prefix..<(b.count - suffix)])

        var operations = (0..<prefix).map { Operation.equal($0, $0) }
        let middle = myers(middleA, middleB) ?? (middleA.indices.map { .delete($0) } + middleB.indices.map { .insert($0) })
        for operation in middle {
            switch operation {
            case .equal(let x, let y): operations.append(.equal(x + prefix, y + prefix))
            case .delete(let x): operations.append(.delete(x + prefix))
            case .insert(let y): operations.append(.insert(y + prefix))
            }
        }
        for index in 0..<suffix {
            operations.append(.equal(a.count - suffix + index, b.count - suffix + index))
        }
        return operations
    }

    /// Myers' greedy algorithm with a per-step trace of the diagonal window, or nil past `maxEdits`.
    private static func myers(_ a: [String], _ b: [String]) -> [Operation]? {
        let n = a.count, m = b.count
        if n == 0 { return b.indices.map { .insert($0) } }
        if m == 0 { return a.indices.map { .delete($0) } }
        let limit = min(n + m, maxEdits)
        let offset = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = []
        var found = false
        search: for d in 0...limit {
            trace.append(Array(v[(offset - d)...(offset + d)]))
            for k in stride(from: -d, through: d, by: 2) {
                var x = k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) ? v[offset + k + 1] : v[offset + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] { x += 1; y += 1 }
                v[offset + k] = x
                if x >= n, y >= m { found = true; break search }
            }
        }
        guard found else { return nil }

        var operations: [Operation] = []
        var x = n, y = m
        for d in stride(from: trace.count - 1, through: 0, by: -1) {
            let window = trace[d]
            func value(_ k: Int) -> Int { window[k + d] }
            let k = x - y
            let previousK = k == -d || (k != d && value(k - 1) < value(k + 1)) ? k + 1 : k - 1
            let previousX = d == 0 ? 0 : value(previousK)
            let previousY = previousX - previousK
            while x > previousX, y > previousY {
                operations.append(.equal(x - 1, y - 1))
                x -= 1; y -= 1
            }
            if d > 0 {
                if x == previousX { operations.append(.insert(y - 1)) } else { operations.append(.delete(x - 1)) }
            }
            x = previousX; y = previousY
        }
        return operations.reversed()
    }
}
