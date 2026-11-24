import AtlasCore
import SwiftUI

/// Library-wide health: manifests, conflicts, broken links, security findings.
struct HealthView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void

    var body: some View {
        ContentUnavailableView("Health", systemImage: "stethoscope")
    }
}

/// Security findings for one copy, shown in the inspector.
struct SkillSecurityView: View {
    let model: LibraryModel
    let location: SkillLocation

    var body: some View {
        ContentUnavailableView("Security", systemImage: "lock.shield")
    }
}
