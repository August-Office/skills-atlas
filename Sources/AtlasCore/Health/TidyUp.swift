import Foundation

/// Everything Atlas can tidy at once without a judgement call: Health fixes that clear an item
/// outright, and Keep One Copy for skills whose copies are all identical.
public struct TidyUpPlan: Sendable {
    public let fixes: [HealthFix]
    public let copies: [KeepOneCopyPlan]

    public init(fixes: [HealthFix], copies: [KeepOneCopyPlan]) {
        self.fixes = fixes
        self.copies = copies
    }

    public var isEmpty: Bool { fixes.isEmpty && copies.isEmpty }
    /// Health items the fixes clear.
    public var problemCount: Int { Set(fixes.flatMap(\.resolvedItemIDs)).count }

    /// One line for Home and the menu bar, such as "3 problems to fix · 9 skills saved twice".
    public var summary: String {
        var parts: [String] = []
        let problems = problemCount
        if problems > 0 { parts.append("\(problems) \(problems == 1 ? "problem" : "problems") to fix") }
        if !copies.isEmpty {
            let twice = copies.allSatisfy { $0.steps.count == 1 }
            let skills = "\(copies.count) \(copies.count == 1 ? "skill" : "skills")"
            parts.append("\(skills) saved \(twice ? "twice" : "more than once")")
        }
        return parts.joined(separator: " · ")
    }
}

/// What Tidy Up did, kept for the result and for Undo.
public struct TidyUpOutcome: Sendable {
    public let fixes: HealthFixOutcome
    public let copies: [KeepOneCopyResult]
    /// Skills chosen for Keep One Copy whose copies weren't identical any more once the fixes ran.
    public let skippedCopies: [(skillName: String, reason: String)]

    public var changedCount: Int { fixes.applied.count + copies.reduce(0) { $0 + $1.changedCount } }
    public var failures: [String] {
        fixes.failures.map { "\($0.skillName): \($0.message)" }
            + copies.flatMap(\.failures).map { "\(($0.path as NSString).abbreviatingWithTildeInPath): \($0.message)" }
            + skippedCopies.map { "\($0.skillName): \($0.reason)" }
    }
}

extension KeepOneCopyPlan {
    /// Plans for skills whose active copies are all the same package, so no version has to be
    /// chosen. A skill with a link to the person's own folder is left for its own sheet: the copy
    /// they edit may not be the one kept.
    public static func identicalCopies(in skills: [Skill]) -> [KeepOneCopyPlan] {
        skills.compactMap { skill -> KeepOneCopyPlan? in
            let comparison = skill.packageComparison
            guard !comparison.isIncomplete, comparison.fingerprints.count == 1 else { return nil }
            return skill.keepOneCopyPlan()
        }
            .filter { !$0.leavesOwnFolderLinks }
            .sorted { $0.skillName.localizedStandardCompare($1.skillName) == .orderedAscending }
    }
}

extension Library {
    /// Plans Tidy Up for a Health report: the fixes that clear warnings and critical items, tried
    /// on copies first, plus Keep One Copy for every skill saved identically in several folders.
    /// Copies packages for the trial runs, so call it off the main thread.
    nonisolated public func tidyUpPlan(report: HealthReport, catalog: Catalog) -> TidyUpPlan {
        let items = report.items.filter { $0.severity >= .warning && $0.mayBeFixable(in: catalog.skills) }
        let fixes = items.isEmpty ? [] : healthFixes(for: items, catalog: catalog).filter { !$0.resolvedItemIDs.isEmpty }
        return TidyUpPlan(fixes: fixes, copies: KeepOneCopyPlan.identicalCopies(in: catalog.skills))
    }

    /// Applies the chosen fixes, then keeps one copy of the chosen skills. Fixing a skill changes
    /// its files, so Keep One Copy is planned again from a fresh scan (with the same `project`
    /// and options as the library's own), and a skill whose copies no longer match is skipped
    /// rather than linked to a version the person didn't review.
    public func applyTidyUp(fixes: [HealthFix], copySkillIDs: Set<String>, project: URL?,
                            includePluginCache: Bool = false, iCloudEnabled: Bool = false) -> TidyUpOutcome {
        let fixed = fixes.isEmpty ? HealthFixOutcome(applied: [], failures: []) : applyHealthFixes(fixes)
        guard !copySkillIDs.isEmpty else { return TidyUpOutcome(fixes: fixed, copies: [], skippedCopies: []) }
        let skills = scan(project: project, includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled).skills
            .filter { copySkillIDs.contains($0.id) }
        let plans = Dictionary(KeepOneCopyPlan.identicalCopies(in: skills).map { ($0.skillID, $0) }, uniquingKeysWith: { first, _ in first })
        var results: [KeepOneCopyResult] = []
        var skipped: [(skillName: String, reason: String)] = []
        for skill in skills.sorted(by: { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }) {
            guard let plan = plans[skill.id] else {
                skipped.append((skill.displayName, "Its copies aren’t identical any more, so Atlas left them. Use Keep One Copy on the skill to choose a version."))
                continue
            }
            results.append(keepOneCopy(plan))
        }
        let found = Set(skills.map(\.id))
        for id in copySkillIDs.subtracting(found).sorted() {
            skipped.append((id, "Atlas couldn’t find this skill after the fixes. Check it in the library."))
        }
        return TidyUpOutcome(fixes: fixed, copies: results, skippedCopies: skipped)
    }

    /// Undoes Tidy Up in reverse: the links first, then the fixes. Returns what couldn't be undone.
    public func undoTidyUp(_ outcome: TidyUpOutcome) -> [String] {
        var problems: [String] = []
        for result in outcome.copies.reversed() {
            problems += undoKeepOneCopy(result).map { "\(($0.path as NSString).abbreviatingWithTildeInPath): \($0.message)" }
        }
        for applied in outcome.fixes.applied.reversed() {
            do { try undoHealthFix(applied) } catch { problems.append("\(applied.fix.skillName): \(error.localizedDescription)") }
        }
        return problems
    }
}

extension KeepOneCopyPlan {
    /// Agents that read any copy these plans change, so they can be reminded to restart.
    public static func affectedAgents(_ plans: [KeepOneCopyPlan]) -> Set<Agent> {
        Set(plans.flatMap { plan in plan.keep.agents + plan.steps.flatMap(\.location.agents) })
    }
}
