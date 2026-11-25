import AtlasCore
import SwiftUI

/// The right-hand side of the library: the inspector for the selected skill, or the bulk panel when
/// several are selected. It reads the selection itself, so changing it doesn't re-evaluate the
/// library window around it.
struct LibraryInspectorPane: View {
    let model: LibraryModel
    let visible: VisibleSkills
    let agent: Agent?
    let remove: () -> Void
    let openDirectorySkill: (DirectorySkill) -> Void

    var body: some View {
        let skills = visible.skills
        let chosen = skills.filter { model.multiSelection.contains($0.id) }
        let selection = skills.first { $0.id == model.selectedSkillID }
        Group {
            if chosen.count > 1 {
                BulkSelectionView(count: chosen.count, agent: agent, remove: remove,
                                  clear: { model.multiSelection = [] })
            } else if let selection {
                SkillInspector(skill: selection, model: model, openDirectorySkill: openDirectorySkill)
                    .id(selection.id)
            } else {
                ContentUnavailableView("Choose a Skill", systemImage: "doc.text.magnifyingglass",
                                       description: Text("Select a skill to read its instructions and see where it lives."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AtlasColor.canvas)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: selection?.id) {
            // Count a skill as opened only once someone stays on it, not when it's auto-selected.
            guard let id = selection?.id else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            model.recordOpening(id)
        }
    }
}
