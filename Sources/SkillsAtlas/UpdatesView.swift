import AtlasCore
import SwiftUI

/// Update checks for skills with a known source.
struct UpdatesView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void

    var body: some View {
        ContentUnavailableView("Updates", systemImage: "arrow.down.circle")
    }
}

/// Source, updates, version history and comparison for one copy, shown in the inspector.
struct SkillVersionsView: View {
    let model: LibraryModel
    let skill: Skill
    let location: SkillLocation

    var body: some View {
        ContentUnavailableView("Versions", systemImage: "clock.arrow.circlepath")
    }
}
