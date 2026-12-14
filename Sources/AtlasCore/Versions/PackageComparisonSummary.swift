/// Facts about the packages Atlas could inspect. A missing digest supplies no evidence
/// of either equality or difference. Partial results can still prove a conflict.
public struct PackageComparisonSummary: Sendable {
    public let fingerprints: Set<String>
    public let uncheckedCount: Int
    public var differs: Bool { fingerprints.count > 1 }
    public var isIncomplete: Bool { uncheckedCount > 0 }

    /// Omit this field in complete reports, preserving the existing JSON shape.
    public var uncheckedCopies: Int? { isIncomplete ? uncheckedCount : nil }

    package init(_ digests: some Sequence<String?>) {
        var known = Set<String>()
        var unchecked = 0
        for digest in digests {
            if let digest { known.insert(digest) } else { unchecked += 1 }
        }
        fingerprints = known
        uncheckedCount = unchecked
    }
}
